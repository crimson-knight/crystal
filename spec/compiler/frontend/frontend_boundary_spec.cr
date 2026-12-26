require "../spec_helper"
require "../../../src/compiler/crystal/frontend/checked_source_record"

private def build_checked_frontend_record : Tuple(Crystal::Program, Crystal::FrontendIncrementalSession::CheckedSourceRecord)
  program = Crystal::Program.new
  program.frontend_check = true
  record = Crystal::FrontendIncrementalSession::CheckedSourceRecord.new
  program.infer_reuse_record = record
  {program, record}
end

describe Crystal::FrontendIncrementalSession::CheckedSourceRecord do
  describe "#add_require" do
    it "records the lookup, its caller, and the resolved files" do
      program, record = build_checked_frontend_record
      program.begin_frontend_observation
      record.add_require("./dep", "/app/main.cr", ["/app/dep.cr"])

      record.list_of_requires.should eq([
        Crystal::InferReuse::SourceRecord::RequireResult.new("./dep", "/app/main.cr", ["/app/dep.cr"]),
      ])
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "records an explicit empty lookup without a caller" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_require("dep", nil, [] of String)

        record.list_of_requires.should eq([
          Crystal::InferReuse::SourceRecord::RequireResult.new("dep", nil, [] of String),
        ])
        record.complete_for?(program).should be_true
      end
    end

    context "just past the boundary" do
      it "blocks reuse when the lookup result is missing" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_require("dep", nil, nil)

        record.list_of_requires.first.list_of_found_files.should be_empty
        record.blocked_reason.should eq("incomplete or conflicting frontend observations")
        record.complete_for?(program).should be_false
      end
    end
  end

  describe "#add_program_run" do
    it "records a helper's arguments and stdout" do
      program, record = build_checked_frontend_record
      program.begin_frontend_observation
      record.add_program_run("/app/helper.cr", ["input"], "42\n")
      program.record_macro_program_run("/app/helper.cr", ["input"])

      record.list_of_program_runs.should eq([
        Crystal::InferReuse::SourceRecord::ProgramRun.new("/app/helper.cr", ["input"], "42\n"),
      ])
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "completes two identical attempts with one empty stdout record" do
        program, record = build_checked_frontend_record
        arguments = [] of String
        2_u8.times do
          program.begin_frontend_observation
          record.add_program_run("/app/helper.cr", arguments, "")
          program.record_macro_program_run("/app/helper.cr", arguments)
          record.complete_for?(program).should be_true
        end

        record.list_of_program_runs.should eq([
          Crystal::InferReuse::SourceRecord::ProgramRun.new("/app/helper.cr", arguments, ""),
        ])
        program.frontend_observations.should eq(2_u64)
      end
    end

    context "just past the boundary" do
      it "blocks reuse when the same helper and arguments yield different stdout" do
        program, record = build_checked_frontend_record
        arguments = ["input"]
        program.begin_frontend_observation
        record.add_program_run("/app/helper.cr", arguments, "first")
        program.record_macro_program_run("/app/helper.cr", arguments)
        record.complete_for?(program).should be_true

        program.begin_frontend_observation
        record.add_program_run("/app/helper.cr", arguments, "second")
        program.record_macro_program_run("/app/helper.cr", arguments)

        record.list_of_program_runs.map(&.output).should eq(["first", "second"])
        record.blocked_reason.should eq("conflicting helper observations")
        record.complete_for?(program).should be_false
      end

      it "blocks reuse when the helper has no stdout result" do
        program, record = build_checked_frontend_record
        arguments = [] of String
        program.begin_frontend_observation
        record.add_program_run("/app/helper.cr", arguments, nil)
        program.record_macro_program_run("/app/helper.cr", arguments)

        record.list_of_program_runs.first.output.should be_nil
        record.blocked_reason.should eq("incomplete or conflicting frontend observations")
        record.complete_for?(program).should be_false
      end
    end
  end

  describe "#add_env_read" do
    # These public operations exercise both outcomes of the private completion step.
    it "completes a charged read and preserves its environment value" do
      program, record = build_checked_frontend_record
      program.begin_frontend_observation
      record.complete_for?(program).should be_false
      record.add_env_read("FRONTEND_MODE", "debug")

      record.env_value_by_name["FRONTEND_MODE"].should eq("debug")
      record.blocked_reason.should be_nil
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "completes repeated reads of an unset variable" do
        program, record = build_checked_frontend_record
        2_u8.times do
          program.begin_frontend_observation
          record.complete_for?(program).should be_false
          record.add_env_read("FRONTEND_MODE", nil)
          record.complete_for?(program).should be_true
        end

        record.env_value_by_name.size.should eq(1)
        record.env_value_by_name["FRONTEND_MODE"].should be_nil
      end
    end

    context "just past the boundary" do
      it "preserves the first value and blocks reuse after a conflicting read" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_env_read("FRONTEND_MODE", nil)
        record.complete_for?(program).should be_true

        program.begin_frontend_observation
        record.add_env_read("FRONTEND_MODE", "")

        record.env_value_by_name["FRONTEND_MODE"].should be_nil
        record.blocked_reason.should eq("incomplete or conflicting frontend observations")
        record.complete_for?(program).should be_false
      end
    end
  end

  describe "#add_file_read" do
    it "records the file's exact text" do
      program, record = build_checked_frontend_record
      program.begin_frontend_observation
      record.add_file_read("/app/view.txt", "first\nsecond\n")

      record.content_by_read_file["/app/view.txt"].should eq("first\nsecond\n")
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "distinguishes an empty file from an observed missing file" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_file_read("/app/empty.txt", "")
        program.begin_frontend_observation
        record.add_file_read("/app/missing.txt", nil)

        record.content_by_read_file["/app/empty.txt"].should eq("")
        record.content_by_read_file["/app/missing.txt"].should be_nil
        record.complete_for?(program).should be_true
      end
    end

    context "just past the boundary" do
      it "blocks reuse when a previously empty file is observed missing" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_file_read("/app/view.txt", "")
        record.complete_for?(program).should be_true

        program.begin_frontend_observation
        record.add_file_read("/app/view.txt", nil)

        record.content_by_read_file["/app/view.txt"].should eq("")
        record.blocked_reason.should eq("incomplete or conflicting frontend observations")
        record.complete_for?(program).should be_false
      end
    end
  end

  describe "#add_file_check" do
    it "records that a file exists" do
      program, record = build_checked_frontend_record
      program.begin_frontend_observation
      record.add_file_check("/app/view.txt", true)

      record.existence_by_checked_file["/app/view.txt"].should be_true
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "completes repeated checks of an absent file" do
        program, record = build_checked_frontend_record
        2_u8.times do
          program.begin_frontend_observation
          record.add_file_check("/app/view.txt", false)
          record.complete_for?(program).should be_true
        end

        record.existence_by_checked_file.size.should eq(1)
        record.existence_by_checked_file["/app/view.txt"].should be_false
      end
    end

    context "just past the boundary" do
      it "blocks reuse when successive checks disagree" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_file_check("/app/view.txt", false)
        record.complete_for?(program).should be_true

        program.begin_frontend_observation
        record.add_file_check("/app/view.txt", true)

        record.existence_by_checked_file["/app/view.txt"].should be_false
        record.blocked_reason.should eq("incomplete or conflicting frontend observations")
        record.complete_for?(program).should be_false
      end
    end
  end

  describe "#add_command_output" do
    it "records stdout under the original command" do
      program, record = build_checked_frontend_record
      program.begin_frontend_observation
      record.add_command_output("printf ready", "ready")

      record.output_by_command["printf ready"].should eq("ready")
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "completes a successful command with empty stdout" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_command_output("true", "")

        record.output_by_command["true"].should eq("")
        record.complete_for?(program).should be_true
      end
    end

    context "just past the boundary" do
      it "blocks reuse when a command yields no result" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_command_output("false", nil)

        record.output_by_command["false"].should be_nil
        record.blocked_reason.should eq("incomplete or conflicting frontend observations")
        record.complete_for?(program).should be_false
      end

      it "preserves the first stdout and blocks reuse when a command changes output" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_command_output("version", "1")
        record.complete_for?(program).should be_true

        program.begin_frontend_observation
        record.add_command_output("version", "2")

        record.output_by_command["version"].should eq("1")
        record.blocked_reason.should eq("incomplete or conflicting frontend observations")
        record.complete_for?(program).should be_false
      end
    end
  end

  describe "#complete_for?" do
    it "accepts matching source and helper inventories after all attempts complete" do
      program, record = build_checked_frontend_record
      program.requires.add("/app/main.cr")
      record.add_source("/app/main.cr", "1\n")
      arguments = ["input"]
      program.begin_frontend_observation
      record.add_program_run("/app/helper.cr", arguments, "1\n")
      program.record_macro_program_run("/app/helper.cr", arguments)

      record.text_by_filename["/app/main.cr"].should eq("1\n")
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "accepts empty inventories with zero attempts" do
        program, record = build_checked_frontend_record
        program.frontend_observations.should eq(0_u64)
        record.complete_for?(program).should be_true
      end
    end

    context "just past the boundary" do
      it "rejects one outstanding attempt and accepts its matching registration" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation

        record.blocked_reason.should be_nil
        record.complete_for?(program).should be_false

        record.add_env_read("FRONTEND_MODE", "debug")
        record.env_value_by_name["FRONTEND_MODE"].should eq("debug")
        record.complete_for?(program).should be_true
      end

      it "rejects equal-sized source inventories with different paths" do
        program, record = build_checked_frontend_record
        program.requires.add("/app/main.cr")
        record.complete_for?(program).should be_false
        record.add_source("/app/other.cr", "1\n")

        record.blocked_reason.should be_nil
        record.complete_for?(program).should be_false
      end

      it "rejects a run with a different argument at the same helper path" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_program_run("/app/helper.cr", ["first"], "1\n")
        record.complete_for?(program).should be_false
        program.record_macro_program_run("/app/helper.cr", ["second"])

        record.blocked_reason.should be_nil
        record.complete_for?(program).should be_false
      end
    end
  end
end

describe Crystal::Program do
  describe "#begin_frontend_observation" do
    it "charges each attempt independently of registering evidence" do
      program, record = build_checked_frontend_record
      program.frontend_observations.should eq(0_u64)

      program.begin_frontend_observation
      program.frontend_observations.should eq(1_u64)
      record.add_env_read("FRONTEND_MODE", "debug")
      program.frontend_observations.should eq(1_u64)
      record.complete_for?(program).should be_true

      program.begin_frontend_observation
      program.frontend_observations.should eq(2_u64)
      record.add_env_read("FRONTEND_MODE", "debug")
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "starts charging when both frontend mode and a record are present" do
        program, record = build_checked_frontend_record
        program.frontend_check = false
        program.begin_frontend_observation
        program.frontend_observations.should eq(0_u64)

        program.frontend_check = true
        program.infer_reuse_record = nil
        program.begin_frontend_observation
        program.frontend_observations.should eq(0_u64)

        program.infer_reuse_record = record
        program.begin_frontend_observation
        program.frontend_observations.should eq(1_u64)
        record.add_env_read("FRONTEND_MODE", nil)
        record.complete_for?(program).should be_true
      end
    end

    context "just past the boundary" do
      it "makes a complete record ineligible after one extra unrecorded attempt" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.add_file_check("/app/view.txt", true)
        record.complete_for?(program).should be_true

        program.begin_frontend_observation
        program.frontend_observations.should eq(2_u64)
        record.blocked_reason.should be_nil
        record.complete_for?(program).should be_false
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession::CheckedSourceRecord do
  describe "#complete" do
    it "credits a recorded answer against the operation at its call site" do
      program, record = build_checked_frontend_record
      program.begin_frontend_observation
      record.complete_for?(program).should be_false
      record.add_file_check("candidate.cr", false)
      record.complete_for?(program).should be_true
    end

    context "at the boundary" do
      it "distinguishes the absence of a key from an explicit negative answer" do
        program, record = build_checked_frontend_record
        program.begin_frontend_observation
        record.content_by_read_file.has_key?("read").should be_false
        record.add_file_read("read", nil)
        record.content_by_read_file.has_key?("read").should be_true
        record.complete_for?(program).should be_true
      end
    end

    context "just past the boundary" do
      it "keeps the generation poisoned after a conflicting observation is restored" do
        program, record = build_checked_frontend_record
        {false, true, false}.each do |answer|
          program.begin_frontend_observation
          record.add_file_check("candidate.cr", answer)
        end
        record.complete_for?(program).should be_false
        record.blocked_reason.should eq("incomplete or conflicting frontend observations")
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession::CheckedSourceRecord do
  it "refuses a missing or conflicting second role for the same parsed file" do
    {"1", "2", nil}.each do |value|
      program, record = build_checked_frontend_record
      program.requires.add("both.cr")
      record.add_source("both.cr", "1")
      program.begin_frontend_observation
      record.add_file_read("both.cr", value)
      record.complete_for?(program).should eq(value == "1")
    end
  end
end
