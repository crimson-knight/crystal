require "../../src/compiler/crystal/command/spec_arguments"
require "spec"
require "./spec_helper"
require "../support/argument_binding_proof"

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
        .error.should(eq("Error: 'empty' contains no spec files\n"))
    end
  end

  it "forwards one positional line with -l and several with --location in order" do
    with_tempdir "spec-positional-lines" do
      File.write("first.cr", %(puts ARGV.join("|")\n))
      File.write("second.cr", %(puts "second"\n))

      one = capture_result_within([crystal, "spec", "--no-color", "first.cr:1"])
      one.should be_success
      one.output.should eq("-l|1|--no-color\n")

      several = capture_result_within([crystal, "spec", "--no-color", "first.cr:1", "second.cr:2", "--", "tail"])
      several.should be_success
      several.output.should eq("--location|first.cr:1|--location|second.cr:2|--no-color|tail\nsecond\n")
    end
  end

  it "names the missing file with and without a positional line" do
    with_tempdir "spec-absent-file" do
      {"absent.cr", "absent.cr:1"}.each do |target|
        result = capture_result_within([crystal, "spec", "--no-color", target])
        result.should be_failure(1)
        result.error.should eq("Error: 'absent.cr' is not a file\n")
      end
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
      rule = "A runner value stays with its flag even if it names a compilation target."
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
                arguments = pair + [target, "dir"]
                detail = "#{rule} Arguments #{arguments.inspect}, directory exists #{exists}"
                actual = Crystal::SpecArguments.split_targets(arguments) do |path|
                  scanned << path
                  exists
                end
                arguments.should(eq(pair + [target, "dir"]), detail)
                scanned.should(eq(["dir"]), detail)
                actual.should(eq(exists ? {[target, "dir"], pair} : {[target], pair + ["dir"]}), detail)
              end
            end
          end
        end
      end
    end

    it "leaves empty input, bare dashes, empty tokens and unknown flags out of discovery" do
      empty = [] of String
      Crystal::SpecArguments.split_targets(empty) { fail "empty input cannot name a directory" }.should eq({empty, empty})
      {"", "-", "-v", "--verbose", "--unknown", "-vx", "-vdir", "--verbose=dir"}.each do |token|
        result = Crystal::SpecArguments.split_targets([token]) { fail "a flag or empty token cannot name a directory" }
        result.should eq({empty, [token]})
      end
    end

    it "consults the directory only for free positional names as paths appear and disappear" do
      rule = "Only a free file, file and line or existing directory becomes a target."
      observations = [] of String
      parser = Spec::CLI.new.option_parser
      flags = parser.@handlers.keys + ["-x", "--unknown", "-vx"]
      flags.each do |flag|
        handler = parser.@handlers[flag]?
        required = handler ? handler.value_type.required? : false
        prefixes = [flag]
        prefixes << (flag.starts_with?("--") ? "#{flag}=" : "#{flag}name") if required
        prefixes.each do |form|
          attached = form != flag
          claimed = required && !attached
          {"", "-", "dir", "a.cr", "a.cr:1", "--verbose", "--unknown"}.each do |value|
            file = value == "a.cr" || value == "a.cr:1"
            name = value == "dir"
            {false, true, false}.each do |exists|
              arguments = [form, value]
              detail = "#{rule} Arguments #{arguments.inspect}, directory exists #{exists}"
              scanned = [] of String
              targets, runtime = Crystal::SpecArguments.split_targets(arguments) do |path|
                scanned << path
                exists
              end
              selected = !claimed && (file || (name && exists))
              arguments.should(eq([form, value]), detail)
              scanned.should(eq(!claimed && name ? [value] : [] of String), detail)
              targets.should(eq(selected ? [value] : [] of String), detail)
              runtime.should(eq(selected ? [form] : arguments), detail)
              observations << "(violates #{required} #{attached} #{file} #{name} #{exists} #{!scanned.empty?} #{!targets.empty?})"
            end
          end
        end
      end
      question = ArgumentBindingProof.question(rule,
        "required attached file name exists-path scanned selected",
        "(let ((free (or (not required) attached))) (or (xor scanned (and free name)) (xor selected (and free (or file (and name exists-path))))))",
        observations)
      question.should eq(File.read(File.join(__DIR__, "spec_arguments.smt2")))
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
