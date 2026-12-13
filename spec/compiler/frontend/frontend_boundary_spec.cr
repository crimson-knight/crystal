require "../spec_helper"
require "../../support/env"
require "../../../src/compiler/crystal/frontend/target_profile"
require "../../../src/compiler/crystal/frontend/memory_limit"
require "../../../src/compiler/crystal/frontend/ast_depth"
require "../../../src/compiler/crystal/frontend/frontend_reactor"

describe Crystal::Program::InProcessMacroStatus do
  describe ".new" do
    it "encodes helper success in one byte" do
      ok = Crystal::Program::InProcessMacroStatus.new(0_u8)
      ok.exit_code.should be_a(UInt8)
      ok.success?.should be_true
      ok.to_s.should eq("0")
    end

    context "at the boundary of the two helper outcomes" do
      it "reports code one as failure" do
        failure = Crystal::Program::InProcessMacroStatus.new(1_u8)
        failure.exit_code.should eq(1_u8)
        failure.success?.should be_false
        failure.to_s.should eq("1")
      end
    end

    context "just past the boundary of the two helper outcomes" do
      it "rejects a reactor refusal as a helper status" do
        expect_raises(ArgumentError, "invalid helper exit code 2") do
          Crystal::Program::InProcessMacroStatus.new(2_u8)
        end
      end
    end
  end
end

describe Crystal::FrontendCheckResponse do
  describe "#exit_code" do
    it "reports success for a default response" do
      response = Crystal::FrontendCheckResponse.from_json("{}")
      response.exit_code.should be_a(UInt8)
      response.exit_code.should eq(0_u8)
    end

    context "at the boundary of a recoverable refusal" do
      it "distinguishes refusal from a failed type check" do
        Crystal::FrontendCheckResponse.new(status: "refused").exit_code.should eq(2)
        Crystal::FrontendCheckResponse.new(status: "error").exit_code.should eq(1)
      end
    end

    context "just past the boundary of recognized statuses" do
      it "fails closed on an unfamiliar or empty status" do
        {"other", ""}.each do |status|
          response = Crystal::FrontendCheckResponse.new(status: status)
          response.ok?.should be_false
          response.exit_code.should eq(1)
        end
      end
    end
  end
end

describe Crystal::FrontendMemoryLimit do
  describe ".validation_error" do
    it "accepts a positive cap" do
      Crystal::FrontendMemoryLimit.validation_error(1_i64).should be_nil
    end

    context "at the boundary of a wasm32 word" do
      it "accepts zero and the largest heap size" do
        Crystal::FrontendMemoryLimit.validation_error(0_i64).should be_nil
        Crystal::FrontendMemoryLimit.validation_error(4_294_967_295_i64).should be_nil
      end
    end

    context "just past the boundary of a wasm32 word" do
      it "names the invalid value on either side of the range" do
        {-1_i64, 4_294_967_296_i64}.each do |bytes|
          error = Crystal::FrontendMemoryLimit.validation_error(bytes)
          error.should_not be_nil
          error.should eq("memory_limit_bytes must be between 0 and 4294967295, got #{bytes}")
        end
      end
    end
  end

  describe ".apply" do
    it "resets the cap for an omitted request field" do
      request = Crystal::FrontendCheckRequest.from_json("{}")
      request.memory_limit_bytes.should eq(0_i64)
      Crystal::FrontendMemoryLimit.apply(request.memory_limit_bytes).should be_nil
    end

    context "at the boundary of the heap limit" do
      it "sets the largest legal cap and resets it to unlimited" do
        Crystal::FrontendMemoryLimit.apply(4_294_967_295_i64).should be_nil
        Crystal::FrontendMemoryLimit.apply(0_i64).should be_nil
      ensure
        Crystal::FrontendMemoryLimit.reset
      end
    end

    context "just past the boundary of the heap limit" do
      it "raises before setting an unrepresentable heap size" do
        {-1_i64, 4_294_967_296_i64}.each do |bytes|
          expect_raises(ArgumentError, "memory_limit_bytes must be between 0 and 4294967295, got #{bytes}") do
            Crystal::FrontendMemoryLimit.apply(bytes)
          end
        end
      end
    end
  end
end

describe Crystal::CleanupTransformer do
  describe "#forget_replaced_def" do
    it "removes all pending edges incident to a replaced member and keeps live edges" do
      cleanup = Crystal::Program.new.cleanup_transformer
      retired = Crystal::Def.new("retired")
      live = Crystal::Def.new("live")
      other = Crystal::Def.new("other")
      dependents = cleanup.@pending_callers
      targets = cleanup.@pending_callees
      callers = Set(Crystal::Def).new.compare_by_identity
      callers << retired << live
      dependents[live] = callers
      dependents[retired] = Set(Crystal::Def).new.compare_by_identity << other
      targets[other] = retired
      targets[retired] = live
      targets[live] = live
      callers.size.should eq(2)
      cleanup.forget_replaced_def(retired)
      callers.size.should eq(1)
      callers.first.should be(live)
      dependents.has_key?(retired).should be_false
      targets.has_key?(other).should be_false
      targets.has_key?(retired).should be_false
      targets[live].should be(live)
      cleanup.forget_replaced_def(live)
      dependents.empty?.should be_true
      targets.empty?.should be_true
    end

    it "forgets only the replaced definition even if its replacement has the same name" do
      cleanup = Crystal::Program.new.cleanup_transformer
      original = Crystal::Def.new("answer")
      replacement = Crystal::Def.new("answer")
      cleanup.transformed_defs_count.should eq(0_u32)
      cleanup.transform_typed_def(original)
      cleanup.transformed_defs_count.should eq(1_u32)
      cleanup.transform_typed_def(replacement)
      cleanup.transformed_defs_count.should eq(2_u32)
      cleanup.forget_replaced_def(original)
      cleanup.transformed_defs_count.should eq(1_u32)
      cleanup.transform_typed_def(replacement)
      cleanup.transformed_defs_count.should eq(1_u32)
      cleanup.forget_replaced_def(replacement)
      cleanup.transformed_defs_count.should eq(0_u32)
    end

    context "at the boundary of an empty set" do
      it "accepts a definition that has yet to be transformed" do
        cleanup = Crystal::Program.new.cleanup_transformer
        cleanup.forget_replaced_def(Crystal::Def.new("absent"))
        cleanup.transformed_defs_count.should eq(0_u32)
      end
    end

    context "just past the boundary of a single removal" do
      it "keeps the outstanding definition when a removal repeats" do
        cleanup = Crystal::Program.new.cleanup_transformer
        removed = Crystal::Def.new("removed")
        cleanup.transform_typed_def(removed)
        cleanup.transform_typed_def(Crystal::Def.new("kept"))
        cleanup.forget_replaced_def(removed)
        cleanup.forget_replaced_def(removed)
        cleanup.transformed_defs_count.should_not eq(0_u32)
        cleanup.transformed_defs_count.should eq(1_u32)
      end
    end
  end
end

describe Crystal::FrontendReactor do
  describe ".check_from_files" do
    before_each { Crystal::FrontendReactor.reset_session }
    after_each { Crystal::FrontendReactor.reset_session }

    it "writes a typed response and starts cold again after a reset" do
      with_tempfile("source.cr", "request.json", "response.json") do |entry, request, response|
        File.write(entry, "1\n")
        File.write(request, Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty").to_json)
        {"cold_full", "unchanged"}.each do |mode|
          Crystal::FrontendReactor.check_from_files(request, response).should eq(0)
          Crystal::FrontendCheckResponse.from_json(File.read(response)).mode.should eq(mode)
        end
        Crystal::FrontendReactor.reset_session
        Crystal::FrontendReactor.check_from_files(request, response).should eq(0)
        Crystal::FrontendCheckResponse.from_json(File.read(response)).mode.should eq("cold_full")
      end
    end

    context "at the boundary of a valid JSON request" do
      it "reports a missing entry as a validation error" do
        with_tempfile("request.json", "response.json") do |request, response|
          File.write(request, "{}")
          Crystal::FrontendReactor.check_from_files(request, response).should eq(1)
          result = Crystal::FrontendCheckResponse.from_json(File.read(response))
          result.mode.should eq("cold_full")
          result.list_of_diagnostics.first.message.should eq("entry_filename is required")
        end
      end
    end

    context "just past the boundary of a readable request" do
      it "writes distinct faults for an absent file and malformed JSON" do
        with_tempfile("request.json", "response.json") do |request, response|
          Crystal::FrontendReactor.check_from_files(request, response).should eq(1)
          missing = Crystal::FrontendCheckResponse.from_json(File.read(response))
          missing.mode.should eq("reactor_fault")
          missing.list_of_diagnostics.first.message.should contain(request)
          File.write(request, "{")
          Crystal::FrontendReactor.check_from_files(request, response).should eq(1)
          malformed = Crystal::FrontendCheckResponse.from_json(File.read(response))
          malformed.ok?.should be_false
          malformed.mode.should eq("reactor_fault")
          malformed.list_of_diagnostics.first.message.should contain("JSON::")
        end
      end
    end
  end
end

# Exercise the parser, require visitor and macro interpreter through the same
# program configuration as the reactor, including the frontend depth guard.
private def check_frontend_snippet(entry : String, source : String) : Crystal::FrontendCheckResponse
  File.write(entry, source)
  request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
  Crystal::FrontendIncrementalSession.new.check(request)
end

private def check_expansion(operators : UInt8) : Crystal::FrontendCheckResponse
  with_tempfile("expanded.cr") do |entry|
    check_frontend_snippet(entry, <<-CRYSTAL)
      macro emit_chain
        {% for i in 0...#{operators} %}true && {% end %}true
      end
      emit_chain
      CRYSTAL
  end
end

describe Crystal::Program do
  describe "#macro_compile" do
    it "keeps disk reuse available for ordinary compiler runs" do
      with_tempfile("ordinary_tool.cr") do |helper|
        File.write(helper, "puts 10\n")
        program = Crystal::Program.new
        program.frontend_check?.should be_false
        program.macro_compile(helper).reused.should be_false
        program.macro_compile(helper).reused.should be_true
      end
    end

    context "at the boundary of a native frontend check" do
      it "rebuilds a cached helper even when its length and mtime are preserved" do
        with_tempfile("fresh_tool.cr") do |helper|
          File.write(helper, "puts 10\n")
          program = Crystal::Program.new
          program.frontend_check = true
          initial = program.macro_compile(helper)
          Process.capture(initial.filename).should eq("10\n")
          stamp = File.info(helper).modification_time
          File.write(helper, "puts 11\n")
          File.utime(stamp, stamp, helper)
          fresh = program.macro_compile(helper)
          fresh.reused.should be_false
          Process.capture(fresh.filename).should eq("11\n")
        end
      end
    end

    context "just past the boundary of a readable helper" do
      it "reports a missing source before executing a cached binary" do
        with_tempfile("removed_tool.cr") do |helper|
          program = Crystal::Program.new
          program.frontend_check = true
          File.write(helper, "puts 10\n")
          program.macro_compile(helper).reused.should be_false
          File.delete(helper)
          expect_raises(File::NotFoundError) { program.macro_compile(helper) }
        end
      end
    end
  end

  describe "#parse_macro_source" do
    it "checks a generated expression" do
      check_expansion(2_u8).ok?.should be_true
    end

    context "at the boundary of a generated AST" do
      it "accepts exactly 128 nested nodes" do
        check_expansion(127_u8).ok?.should be_true
      end
    end

    context "just past the boundary of a generated AST" do
      it "rejects the 129th node at the macro call site" do
        result = check_expansion(128_u8)
        result.ok?.should be_false
        result.list_of_diagnostics.last.file.should eq(result.entry_filename)
        result.list_of_diagnostics.last.message.should contain("syntax nesting too deep (exceeds 128)")
      end
    end
  end
end

describe Crystal::SemanticVisitor do
  describe "#visit" do
    it "resolves a relative require from the entry file" do
      with_tempfile("main.cr", "dep.cr") do |entry, dependency|
        File.write(dependency, "VALUE = 42\n")
        check_frontend_snippet(entry, "require \"./dep\"\nVALUE\n").ok?.should be_true
      end
    end

    context "at the boundary of a required AST" do
      it "accepts 128 levels" do
        with_tempfile("main.cr", "dep.cr") do |entry, dependency|
          File.write(dependency, "true && " * 127 + "true\n")
          check_frontend_snippet(entry, "require \"./dep\"\n").ok?.should be_true
        end
      end
    end

    context "just past the boundary of a required AST" do
      it "distinguishes missing source from an excessive depth in that source" do
        with_tempfile("main.cr", "dep.cr") do |entry, dependency|
          source = "require \"./dep\"\n"
          missing = check_frontend_snippet(entry, source)
          missing.ok?.should be_false
          missing.list_of_diagnostics.last.message.should contain("can't find file './dep'")
          File.write(dependency, "true && " * 128 + "true\n")
          too_deep = check_frontend_snippet(entry, source)
          too_deep.ok?.should be_false
          too_deep.list_of_diagnostics.last.message.should contain("syntax nesting too deep (exceeds 128)")
        end
      end
    end
  end
end

private def check_shard_version(manifest : String) : Crystal::FrontendCheckResponse
  with_tempfile("shard with spaces") do |dir|
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "shard.yml"), manifest)
    check_frontend_snippet(File.join(dir, "version.cr"), <<-'CRYSTAL')
      {% begin %}
        VERSION = {{ `shards version "#{__DIR__}"`.strip.stringify }}
      {% end %}
      {% raise "unexpected version #{VERSION.id}" unless VERSION == "2.1.0" %}
      CRYSTAL
  end
end

describe Crystal::MacroInterpreter do
  describe "#interpret_run" do
    it "checks content at the same timestamp for the helper and a transitive source" do
      with_tempfile("invoke.cr", "tool.cr", "tool_input.cr") do |entry, helper, dependency|
        File.write(entry, %({{ run("./tool") }}\n))
        File.write(helper, "require \"./tool_input\"\nputs VALUE\n")
        File.write(dependency, "VALUE = 41\n")
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        session.check(request).ok?.should be_true
        session.check(request).mode.should eq("unchanged")
        { {dependency, "VALUE = 42\n"}, {helper, "require \"./tool_input\"\nputs false\n"} }.each do |(path, replacement)|
          stamp = File.info(path).modification_time
          replacement.bytesize.should eq(File.read(path).bytesize)
          File.write(path, replacement)
          File.utime(stamp, stamp, path)
          changed = session.check(request)
          changed.refused?.should be_true
          changed.refusal_reason.should contain("macro program #{helper} output changed")
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
        end
      end
    end

    it "records the original relative helper lookup alongside its resolved path" do
      with_tempfile("caller.cr", "helper.cr") do |entry, helper|
        File.write(helper, "puts 42\n")
        File.write(entry, %({{ run("./helper") }}\n))
        session = Crystal::FrontendIncrementalSession.new
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        result = session.check(request)
        result.ok?.should(be_true, result.list_of_diagnostics.to_s)
        kept = session.@kept_state || fail "expected a typed program"
        lookup = kept.source_record.list_of_requires.find { |item| item.filename == "./helper" }
        fail "missing helper lookup" unless lookup
        lookup.relative_to.should eq(entry)
        lookup.list_of_found_files.should eq([helper])
        session.check(request).mode.should eq("unchanged")
        File.delete(helper)
        refused = session.check(request)
        refused.refused?.should be_true
        refused.refusal_reason.should contain(%(require "./helper" resolves to different files))
      end
    end

    context "at the boundary of directory fallback" do
      it "invalidates a nested helper when its preferred sibling appears" do
        with_tempfile("caller.cr", "helper", "helper.cr") do |entry, dir, preferred|
          Dir.mkdir_p(dir)
          File.write(File.join(dir, "helper.cr"), "puts 1\n")
          File.write(entry, %({{ run("./helper") }}\n))
          session = Crystal::FrontendIncrementalSession.new
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          session.check(request).ok?.should be_true
          session.check(request).mode.should eq("unchanged")
          File.write(preferred, "puts 2\n")
          refused = session.check(request)
          refused.refused?.should be_true
          refused.refusal_reason.should contain(%(require "./helper" resolves to different files))
        end
      end
    end

    context "just past the boundary of a resolvable helper" do
      it "reports the missing helper at its call site" do
        with_tempfile("caller.cr") do |entry|
          response = check_frontend_snippet(entry, %({{ run("./absent") }}\n))
          response.ok?.should be_false
          response.list_of_diagnostics.last.file.should eq(entry)
          response.list_of_diagnostics.last.message.should contain("error executing macro 'run'")
          response.list_of_diagnostics.last.message.should contain("./absent")
        end
      end
    end
  end

  describe "#interpret_system" do
    it "reads a quoted path through the in-process shards helper" do
      check_shard_version("version: 2.1.0 # release\n").ok?.should be_true
    end

    context "at the boundary of the top-level manifest" do
      it "uses the top-level version after an indented dependency version" do
        check_shard_version("dependencies:\n  dep:\n    version: 1.0.0\nversion: '2.1.0'\n").ok?.should be_true
      end
    end

    context "just past the boundary of the requested version" do
      it "passes the changed value to the macro and reports its rejection" do
        result = check_shard_version("version: \"2.1.1\"\n")
        result.ok?.should be_false
        result.list_of_diagnostics.first.message.should contain("unexpected version 2.1.1")
      end
    end
  end
end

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

describe Crystal::MacroInterpreter do
  describe "#interpret_env" do
    it "expands a configured value and reuses it on the next check" do
      with_tempfile("boundary-env-value.cr") do |entry|
        with_env("CRYSTAL_FRONTEND_BOUNDARY_ENV": "ready") do
          File.write(entry, <<-'CRYSTAL')
            {% raise "expected ready" unless env("CRYSTAL_FRONTEND_BOUNDARY_ENV") == "ready" %}
            CRYSTAL
          request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
          session = Crystal::FrontendIncrementalSession.new
          session.check(request).ok?.should be_true

          reused = session.check(request)
          reused.ok?.should be_true
          reused.mode.should eq("unchanged")
        end
      end
    end

    context "at the boundary" do
      it "expands an empty value as a string and an unset value as nil" do
        with_tempfile("boundary-env-empty.cr") do |entry|
          with_env("CRYSTAL_FRONTEND_BOUNDARY_EMPTY": "", "CRYSTAL_FRONTEND_BOUNDARY_UNSET": nil) do
            response = check_frontend_snippet(entry, <<-'CRYSTAL')
              {% raise "expected an empty string" unless env("CRYSTAL_FRONTEND_BOUNDARY_EMPTY") == "" %}
              {% raise "expected nil" unless env("CRYSTAL_FRONTEND_BOUNDARY_UNSET") == nil %}
              CRYSTAL
            response.ok?.should be_true
          end
        end
      end
    end

    context "just past the boundary" do
      it "refuses reuse when an observed unset variable becomes an empty string" do
        with_tempfile("boundary-env-changed.cr") do |entry|
          with_env("CRYSTAL_FRONTEND_BOUNDARY_ENV": nil) do
            File.write(entry, <<-'CRYSTAL')
              {% raise "expected an unset variable" unless env("CRYSTAL_FRONTEND_BOUNDARY_ENV") == nil %}
              CRYSTAL
            request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
            session = Crystal::FrontendIncrementalSession.new
            session.check(request).ok?.should be_true
            session.check(request).mode.should eq("unchanged")

            ENV["CRYSTAL_FRONTEND_BOUNDARY_ENV"] = ""
            changed = session.check(request)
            changed.refused?.should be_true
            changed.refusal_reason.should eq("environment variable CRYSTAL_FRONTEND_BOUNDARY_ENV changed")

            cold = session.check(request)
            cold.ok?.should be_false
            cold.list_of_diagnostics.last.message.should contain("expected an unset variable")
          end
        end
      end
    end
  end

  describe "#interpret_read_file" do
    it "expands exact file contents and reuses the observation on the next check" do
      with_tempfile("boundary-read-value.cr", "boundary-read-value.txt") do |entry, input|
        content = "first\nsecond\n"
        File.write(input, content)
        File.write(entry, %({% raise "unexpected file contents" unless read_file(#{input.to_json}) == #{content.to_json} %}\n))
        request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
        session = Crystal::FrontendIncrementalSession.new
        session.check(request).ok?.should be_true

        reused = session.check(request)
        reused.ok?.should be_true
        reused.mode.should eq("unchanged")
      end
    end

    context "at the boundary" do
      it "reads empty files as strings and missing optional files as nil" do
        with_tempfile("boundary-read-empty.cr", "boundary-read-empty.txt", "boundary-read-optional.txt") do |entry, empty, missing|
          File.write(empty, "")
          response = check_frontend_snippet(entry, <<-CRYSTAL)
            {% raise "expected an empty string" unless read_file(#{empty.to_json}) == "" %}
            {% raise "expected nil" unless read_file?(#{missing.to_json}) == nil %}
            CRYSTAL
          response.ok?.should be_true
        end
      end
    end

    context "just past the boundary" do
      it "reports a failed required read at the macro call site" do
        with_tempfile("boundary-read-required.cr", "boundary-read-missing.txt") do |entry, missing|
          response = check_frontend_snippet(entry, %({{ read_file(#{missing.to_json}) }}\n))

          response.ok?.should be_false
          response.list_of_diagnostics.last.file.should eq(entry)
          response.list_of_diagnostics.last.message.should contain("Error opening file with mode 'r'")
          response.list_of_diagnostics.last.message.should contain(File.basename(missing))
        end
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

describe Crystal::FrontendReactor do
  it "drops the old generation even when decoding a force request fails" do
    with_tempfile("source.cr", "request.json", "response.json") do |entry, request, response|
      File.write(entry, "1\n")
      valid = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty").to_json
      { {valid, "cold_full"}, {valid, "unchanged"}, {"{", "reactor_fault"}, {valid, "cold_full"} }.each do |payload, mode|
        File.write(request, payload)
        Crystal::FrontendReactor.check_from_files(request, response).should eq(mode == "reactor_fault" ? 1_u8 : 0_u8)
        Crystal::FrontendCheckResponse.from_json(File.read(response)).mode.should eq(mode)
      end
    end
  end
end

describe Crystal::FrontendTargetProfile do
  describe ".checked_target" do
    it "recognizes architecture aliases" do
      Crystal::FrontendTargetProfile.checked_target("amd64-unknown-linux-gnu").architecture.should eq("x86_64")
    end

    context "at the boundary of supported targets" do
      it "accepts the WASI frontend target and the smallest supported pointer width" do
        Crystal::FrontendTargetProfile.checked_target("wasm32-unknown-wasi").pointer_bit_width.should eq(32)
        Crystal::FrontendTargetProfile.checked_target("avr-unknown-unknown").pointer_bit_width.should eq(16)
      end
    end

    context "just past the boundary of supported targets" do
      it "rejects missing and unsupported triples with a named error" do
        expect_raises(Crystal::Codegen::Target::Error, "Invalid target triple") { Crystal::FrontendTargetProfile.checked_target("") }
        expect_raises(Crystal::Codegen::Target::Error, "unsupported target architecture: riscv64") do
          Crystal::FrontendTargetProfile.checked_target("riscv64-unknown-linux-gnu")
        end
      end
    end
  end
end

describe Crystal::FrontendMemoryLimit do
  describe ".reset" do
    it "restores the host callback after replacing a positive budget" do
      original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
      Crystal::FrontendMemoryLimit.apply(4_294_967_295_i64)
      active = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
      active.pointer.should_not eq(original.pointer)
      Crystal::FrontendMemoryLimit.apply(4_294_967_294_i64)
      Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(active.pointer)
      Crystal::FrontendMemoryLimit.reset
      Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
    ensure
      Crystal::FrontendMemoryLimit.reset
    end

    context "at the boundary of an absent limit" do
      it "leaves an uncapped callback unchanged through repeated resets" do
        original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
        Crystal::FrontendMemoryLimit.apply(0_i64)
        Crystal::FrontendMemoryLimit.reset
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
      end
    end

    context "just past the boundary of a valid request" do
      it "restores the callback on an invalid entry after installing a limit" do
        original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
        response = Crystal::FrontendIncrementalSession.new.check(Crystal::FrontendCheckRequest.new(memory_limit_bytes: 4_294_967_295_i64))
        response.ok?.should be_false
        response.list_of_diagnostics.first.message.should eq("entry_filename is required")
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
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

describe Crystal::FrontendIncrementalSession do
  it "discards a conflicting cold read and rechecks the modified file" do
    with_tempfile("dual-role.cr", "dual-input.cr") do |entry, input|
      File.write(input, "1\n")
      File.write(entry, <<-'CRYSTAL'.sub("INPUT_FILE", input).sub("INPUT_FILE", input))
        require "./dual-input"
        {{ `printf ')\\n' > 'INPUT_FILE'` }}
        {{ read_file("INPUT_FILE").size }}
        CRYSTAL
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
      session = Crystal::FrontendIncrementalSession.new
      session.check(request).ok?.should be_true
      session.@kept_state.should be_nil
      retry_result = session.check(request)
      retry_result.mode.should eq("cold_full")
      retry_result.ok?.should be_false
      retry_result.list_of_diagnostics.should eq(Crystal::FrontendIncrementalSession.new.check(request).list_of_diagnostics)
    end
  end

  it "resolves manifest commands ahead of legacy target profile output" do
    with_tempfile("profile-app") do |dir|
      Dir.mkdir_p(dir)
      entry = File.join(dir, "main.cr")
      profile = File.join(dir, "target.json")
      manifest = File.join(dir, "shard.yml")
      File.write(manifest, "version: 1.0.0\n")
      File.write(profile, Crystal::FrontendTargetProfile.new("wasm32-unknown-wasi", macro_shell_answers_by_command: {"shards version #{dir}" => "1.0.0\n"}).to_json)
      File.write(entry, <<-'CRYSTAL')
        {% raise "live version" unless `shards version #{__DIR__}`.strip == "1.0.0" %}
        CRYSTAL
      session = Crystal::FrontendIncrementalSession.new
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, target_profile_path: profile, prelude: "empty")
      session.check(request).ok?.should be_true
      session.check(request).mode.should eq("unchanged")
      File.write(manifest, "version: 2.0.0\n")
      session.check(request).refused?.should be_true
      session.check(request).list_of_diagnostics.first.message.should contain("live version")
      File.delete(manifest)
      session.check(request).list_of_diagnostics.last.message.should contain("cannot resolve shards version")
    end
  end
end

describe Crystal::FrontendIncrementalSession do
  it "hands off cold work before publication and preserves only the completed retype count" do
    with_tempfile("checkout.cr") do |entry|
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
      session = Crystal::FrontendIncrementalSession.new
      File.write(entry, "def number : Int32\n  8\nend\nnumber\n")
      cold = expect_raises(Crystal::FrontendIncrementalSession::ColdPassRequired, "fresh heap") do
        session.check(request, pause_before_full: true)
      end
      cold.retyped.should be_nil
      session.@kept_state.should be_nil
      session.check(request).mode.should eq("cold_full")
      File.write(entry, "def number : Int32\n  9\nend\nnumber\n")
      session.check(request, pause_before_full: true).mode.should eq("incremental_retype")
      File.write(entry, "def number : Int32\n  x = 10; x\nend\nnumber\n")
      handoff = expect_raises(Crystal::FrontendIncrementalSession::ColdPassRequired, "fresh heap") do
        session.check(request, pause_before_full: true)
      end
      handoff.retyped.should eq(1_u32)
      session.@kept_state.should be_nil
      fresh = Crystal::FrontendIncrementalSession.new
      confirmed = fresh.check(request, confirming: handoff.retyped)
      confirmed.mode.should eq("incremental_retype")
      confirmed.retyped_defs_count.should eq(1_u32)
      fresh.check(request).mode.should eq("unchanged")
    end
  end
end

describe Crystal::FrontendIncrementalSession do
  it "rejects malformed bytes in cold and warm entry and required sources and recovers" do
    with_tempfile("utf-main.cr", "utf-dep.cr") do |entry, dependency|
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
      {entry, dependency}.each do |file|
        session = Crystal::FrontendIncrementalSession.new
        valid_entry = "require \"./utf-dep\"\n"
        File.write(entry, valid_entry)
        File.write(dependency, "1\n")
        2_u8.times do
          File.write(file, Bytes[0xff_u8])
          error = session.check(request)
          error.exit_code.should eq(1_u8)
          error.list_of_diagnostics.last.file.should eq(file)
          error.list_of_diagnostics.last.message.should eq("malformed UTF-8 source")
          session.@kept_state.should be_nil
          File.write(file, file == entry ? valid_entry : "1\n")
          session.check(request).mode.should eq("cold_full")
          session.check(request).mode.should eq("unchanged")
        end
      end
    end
  end

  it "keeps the parent call and helper expansion filenames in their own frames" do
    with_tempfile("origin.cr", "nested_helper.cr") do |entry, helper|
      File.write(entry, %({{ run("./nested_helper") }}\n))
      File.write(helper, <<-'CRYSTAL')
        macro outer
          inner
        end
        macro inner
          missing_from_generated_helper
        end
        outer
        CRYSTAL
      result = check_frontend_snippet(entry, File.read(entry))
      result.exit_code.should eq(1_u8)
      frames = result.list_of_diagnostics
      frames.first.file.should eq(entry)
      frames.last.message.should contain("missing_from_generated_helper")
      frames.last.file.should eq(helper)
      frames.each { |frame| frame.file.in?(entry, helper).should be_true }
      frames.count { |frame| frame.file == helper }.should be >= 2
    end
  end
end

describe Crystal::MacroInterpreter do
  it "reads a quoted top-level key in flow and block mappings" do
    check_shard_version(%("version": "2.1.0"\n)).ok?.should be_true
    check_shard_version(%({dependencies: {dep: {version: 9}}, 'version': 2.1.0})).ok?.should be_true
  end

  it "rejects duplicate keys, malformed mappings and missing version fields" do
    duplicate = check_shard_version(%(version: 2.1.0\n"version": 3.0.0\n))
    duplicate.ok?.should be_false
    duplicate.list_of_diagnostics.last.message.should contain("duplicate shard.yml key: version")
    broken = check_shard_version("version: 2.1.0\nother: [\n")
    broken.ok?.should be_false
    broken.list_of_diagnostics.last.message.should contain("invalid shard.yml")
    absent = check_shard_version("dependencies:\n  dep:\n    version: 2.1.0\n")
    absent.ok?.should be_false
    absent.list_of_diagnostics.last.message.should contain("cannot resolve shards version")
  end

  it "starts the ancestor search only from an existing directory" do
    with_tempfile("version-root") do |root|
      Dir.mkdir_p(root)
      File.write(File.join(root, "shard.yml"), "version: 2.1.0\n")
      entry = File.join(root, "main.cr")
      source = <<-'CRYSTAL'
        {{ `shards version "#{__DIR__}/child"`.strip.stringify }}
        CRYSTAL
      missing = check_frontend_snippet(entry, source)
      missing.ok?.should be_false
      missing.list_of_diagnostics.last.message.should contain("cannot resolve shards version")
      Dir.mkdir_p(File.join(root, "child"))
      check_frontend_snippet(entry, source).ok?.should be_true
      Dir.delete(File.join(root, "child"))
      File.write(File.join(root, "child"), "1")
      check_frontend_snippet(entry, source).ok?.should be_false
    end
  end
end
