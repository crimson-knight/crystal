require "../../src/compiler/crystal/command/spec_arguments"
require "spec"
require "./spec_helper"

describe "`crystal spec`" do
  it "shows usage with --help" do
    Process.capture_result(crystal, "spec", "--help")
      .should(be_success)
      .output.should(contain("Usage: crystal spec"))
  end

  it "runs a spec file" do
    Process.capture_result(crystal, "spec", fixture_path("hello-world_spec.cr"))
      .should(be_success)
  end

  it "runs a spec file given after a runner option" do
    Process.capture_result(crystal, "spec", "-v", fixture_path("hello-world_spec.cr"))
      .should(be_success)
      .output.should(contain("succeeds"))
  end

  it "forwards arguments after -- unchanged to the spec runner" do
    with_tempdir "spec-double-dash" do
      Dir.mkdir("spec")
      Dir.mkdir("extra")
      File.write("spec/argv_spec.cr", %(puts ARGV.join(" ")\n))

      Process.capture_result(crystal, "spec", "--", "-p", "extra", "nonexistent.cr")
        .should(be_success)
        .output.should(contain("-p extra nonexistent.cr"))
    end
  end

  it "errors when a given directory contains no spec files" do
    with_tempdir "spec-empty-dir" do
      Dir.mkdir("empty")

      Process.capture_result(crystal, "spec", "empty")
        .should(be_failure(1))
        .error.should(contain("'empty' contains no spec files"))
    end
  end

  it "keeps bundled runner option values when a matching directory exists" do
    with_tempdir "spec-bundled-option-value" do
      Dir.mkdir("spec")
      Dir.mkdir("passes")
      File.write("spec/sample_spec.cr", %(require "spec"\nit("passes") { 1.should eq(1) }\nit("other") { 1.should eq(2) }\n))

      Process.capture_result(crystal, "spec", "-pe", "passes")
        .should(be_success)
        .output.should(contain("1 examples, 0 failures"))
    end
  end

  it "forwards --location=FILE:LINE to the spec runner" do
    with_tempdir "spec-location-option" do
      Dir.mkdir("spec")
      File.write("spec/sample_spec.cr", %(require "spec"\nit("first") { 1.should eq(1) }\nit("second") { 1.should eq(2) }\n))

      Process.capture_result(crystal, "spec", "--location=spec/sample_spec.cr:2")
        .should(be_success)
        .output.should(contain("1 examples, 0 failures"))
    end
  end

  {% unless flag?(:win32) %}
    it "errors when a given directory cannot be read" do
      pending! "Spec cannot run as superuser" if LibC.getuid == 0

      with_tempdir "spec-unreadable-dir" do
        {0o111, 0o444}.each do |mode|
          Dir.mkdir("locked")
          File.write("locked/sample_spec.cr", "")
          File.chmod("locked", mode)

          Process.capture_result(crystal, "spec", "locked")
            .should(be_failure(1))
            .error.should(match(/Error: .*directory: .locked.: Permission denied\n\z/))
        ensure
          File.chmod("locked", 0o755)
          FileUtils.rm_r("locked")
        end
      end
    end
  {% end %}

  it "treats a directory name with glob characters literally" do
    with_tempdir "spec-glob-dir" do
      Dir.mkdir(".a")
      File.write(".a/other_spec.cr", %(require "spec"\nit("wrong") { 1.should eq(2) }\n))
      Dir.mkdir(".[a]")
      File.write(".[a]/sample_spec.cr", %(require "spec"\nit("ok") { 1.should eq(1) }\n))

      Process.capture_result(crystal, "spec", ".[a]")
        .should(be_success)
        .output.should(contain("1 examples, 0 failures"))
    end
  end
end

describe "spec discovery" do
  it "every run says how many examples it ran" do
    with_tempdir "spec-report" do
      Dir.mkdir("spec")
      File.write("spec/sample_spec.cr", %(require "spec"\nit("fails") { 1.should eq(2) }\n))
      {["--junit_output", "reports"], ["--junit_output", "reports"], ["--junit_output=reports"], ["--", "--junit_output", "reports"]}.each do |arguments|
        report = "reports/output.xml"
        File.write(report, "stale") if Dir.exists?("reports")
        run = capture_result_within([crystal, "spec"] + arguments)
        run.should be_failure(1)
        run.output.should contain("1 examples, 1 failures, 0 errors, 0 pending")
        File.read(report).should contain(%(name="fails"))
      end
    end
  end

  it "reports zero examples when discovery finds no files" do
    with_tempdir "spec-zero" do
      run = capture_result_within([crystal, "spec"])
      run.should be_success
      run.output.should contain("0 examples, 0 failures, 0 errors, 0 pending")
    end
  end

  it "refuses a missing value before adding color flags" do
    run = capture_result_within([crystal, "spec", "--junit_output"])
    run.should be_failure(1)
    run.error.should eq("Error: Missing option: --junit_output\n")
  end
end

describe Crystal::SpecArguments do
  describe ".split_targets" do
    it "keeps every runner value with its option regardless of path state" do
      cli = Spec::CLI.new
      # The parser's registration table is the source of all value-taking forms.
      required = cli.option_parser.@handlers.select { |_, handler| handler.value_type.required? }.keys
      required.sort.should eq(%w(-e --example -l --line --location --tag --order --junit_output).sort)
      required.each do |flag|
        forms = flag.starts_with?("--") ? [flag] : [flag, "-v#{flag[1]}", "-vp#{flag[1]}"]
        forms.each do |form|
          expect_raises(OptionParser::MissingOption, "Missing option: #{form}") do
            Crystal::SpecArguments.split_targets([form]) { false }
          end
          {"dir", "a.cr", "a.cr:1", "--verbose", ""}.each do |value|
            joined = form.starts_with?("--") ? "#{form}=#{value}" : "#{form}#{value}"
            {false, true}.each do |exists|
              target = "a.cr"
              {[form, value], [joined]}.each do |pair|
                next if pair.size == 1 && joined == form
                scanned = [] of String
                actual = Crystal::SpecArguments.split_targets(pair + [target, "dir"]) do |path|
                  scanned << path
                  exists
                end
                scanned.should eq(["dir"])
                actual.should eq(exists ? {[target, "dir"], pair} : {[target], pair + ["dir"]})
              end
            end
          end
        end
      end
    end

    context "at the boundary" do
      it "keeps a value even when the same file is also a target" do
        Crystal::SpecArguments.split_targets(["-e", "a.cr", "a.cr"]) { false }.should eq({["a.cr"], ["-e", "a.cr"]})
      end
    end

    context "just past the boundary" do
      it "rejects a missing last value" do
        expect_raises(OptionParser::MissingOption, "Missing option: --tag") do
          Crystal::SpecArguments.split_targets(["a.cr", "--tag"]) { false }
        end
      end
    end
  end
end
