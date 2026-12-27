require "./spec_helper"
require "../../src/compiler/crystal/frontend/frontend_check_response"
require "../../src/compiler/crystal/frontend/target_profile"

private def host_compiler_info : {String, String}
  version_output = capture_result_within([crystal, "--version"]).output
  target = version_output[/Default target:\s*(\S+)/, 1]? || "aarch64-apple-darwin"
  llvm_version = version_output[/LLVM:\s*(\S+)/, 1]? || "21.1.8"
  {target, llvm_version}
end

# All examples execute the checkout's frontend in a fresh process. Share
# the executable only within this spec run's private temporary directory.
private def build_frontend(source : String, output_name : String) : String
  output_path = File.join(SPEC_TEMPFILE_PATH, output_name)
  return output_path if File.file?(output_path)
  Dir.mkdir_p(SPEC_TEMPFILE_PATH)
  stdlib_src = File.expand_path("src")
  target, llvm_version = host_compiler_info
  env = {
    "CRYSTAL_PATH"                => stdlib_src,
    "CRYSTAL_CONFIG_TARGET"       => target,
    "CRYSTAL_CONFIG_LLVM_VERSION" => llvm_version,
    "CRYSTAL_CONFIG_PATH"         => stdlib_src,
  }
  result = capture_result_within([
    crystal, "build", source,
    "-o", output_path,
    "-Dwithout_llvm", "--no-debug", "--threads", "2", "--error-on-warnings",
  ], env: env, limit: 300.seconds)
  result.should be_success
  output_path
end

private def native_frontend : String
  build_frontend("src/compiler/frontend_main.cr", "frontend-macros")
end

describe "LLVM-free frontend sessions" do
  it "reuses an observed ECR template only while both stdlib markers and the template match" do
    binary = build_frontend(fixture_path("frontend_session.cr"), "frontend-session")
    with_tempfile("session-stdlib") do |directory|
      Dir.mkdir_p(File.join(directory, "ecr"))
      root = File.realpath(directory)
      template = File.join(root, "view.ecr")
      helper = File.join(root, "ecr", "process.cr")
      File.write(File.join(root, "empty.cr"), "")
      File.write(File.join(root, "prelude.cr"), "")
      File.write(helper, "")
      File.write(template, "<% 1 %>")
      File.write(File.join(root, "main.cr"), %({{ run(#{helper.inspect}, #{template.inspect}, "buffer") }}\n))

      result = capture_result_within([binary], chdir: root, env: {"CRYSTAL_PATH" => root})
      result.should be_success
      replies = result.output.lines.map { |line| Crystal::FrontendCheckResponse.from_json(line) }
      replies.size.should eq(11_u8)
      helper_missing = "macro program #{helper} is no longer a stdlib helper"
      {"macro-read file #{template} changed", helper_missing, helper_missing}.each_with_index do |reason, index|
        refusal = replies[3_u8 * index.to_u8 + 2_u8]
        refusal.status.should eq("refused")
        refusal.exit_code.should eq(2_u8)
        refusal.mode.should eq("refused")
        refusal.refusal_reason.should eq(reason)
        refusal.list_of_diagnostics.should be_empty
      end
      4_u8.times do |index|
        cold = replies[3_u8 * index]
        cold.mode.should eq("cold_full")
        cold.exit_code.should eq(0_u8)
        cold.list_of_diagnostics.should be_empty
        retry_reply = replies[3_u8 * index + 1_u8]
        retry_reply.mode.should eq("unchanged")
        retry_reply.exit_code.should eq(0_u8)
        retry_reply.list_of_diagnostics.should eq(cold.list_of_diagnostics)
      end
    end
  end
end

describe "Crystal::MacroInterpreter" do
  describe "#interpret_run" do
    it "processes stdlib ECR templates in-process, resolves the nearest shard.yml version, and handles malformed and missing ECR cleanly" do
      with_tempfile("amber-like-fixture") do |app_dir|
        frontend_bin = native_frontend

        shard_src_dir = File.join(app_dir, "lib", "sample_shard", "src", "sample_shard")
        views_dir = File.join(app_dir, "src", "views")
        controllers_dir = File.join(app_dir, "src", "controllers")
        Dir.mkdir_p(shard_src_dir)
        Dir.mkdir_p(views_dir)
        Dir.mkdir_p(controllers_dir)

        # Both an outer app `shard.yml` (0.0.1) and the nearer shard `shard.yml` (1.4.2) exist;
        # single-quoted `<<-'CRYSTAL'` preserves literal `#{__DIR__}` inside the generated file.
        File.write(File.join(app_dir, "shard.yml"), "name: host_app\nversion: 0.0.1\n")
        File.write(File.join(app_dir, "lib", "sample_shard", "shard.yml"), "name: sample_shard\nversion: 1.4.2\n")
        File.write(File.join(shard_src_dir, "version.cr"), <<-'CRYSTAL')
          module SampleShard
            {% begin %}
              VERSION = {{ `shards version #{__DIR__}`.strip.stringify }}
            {% end %}
          end
          CRYSTAL

        template_path = File.join(views_dir, "index.ecr")
        File.write(template_path, "<h1><%= SampleShard::VERSION %> - <%= greeting_count %></h1>\n")

        controller_path = File.join(controllers_dir, "home_controller.cr")
        valid_controller_source = <<-CRYSTAL
          require "ecr"
          require "../../lib/sample_shard/src/sample_shard/version"

          {% raise "expected SampleShard::VERSION == 1.4.2, got \#{SampleShard::VERSION}" unless SampleShard::VERSION == "1.4.2" %}

          class HomeController
            def greeting_count : Int32
              3
            end

            def index : String
              ECR.render("src/views/index.ecr")
            end
          end

          puts HomeController.new.index
          CRYSTAL
        File.write(controller_path, valid_controller_source)

        crystal_path = "#{File.expand_path("src")}:#{File.join(app_dir, "lib")}"
        clean = capture_result_within(
          [frontend_bin, "--error-format", "json", controller_path],
          env: {"CRYSTAL_PATH" => crystal_path},
          chdir: app_dir,
        )
        clean.should be_success
        clean.status.exit_code.should eq(0)
        clean.output.should contain(%("status":"ok"))
        clean.output.should contain(%("warnings":0))

        profile_path = File.join(app_dir, "profile.json")
        env = {"CRYSTAL_PATH" => crystal_path}
        recorded = capture_result_within([frontend_bin, "--record-target-profile", profile_path, controller_path], env: env, chdir: app_dir)
        recorded.should be_success
        File.read(profile_path).should_not contain("shards version")
        profile = Crystal::FrontendTargetProfile.load(profile_path)
        profile.macro_shell_answers_by_command["shards version #{shard_src_dir}"] = "1.4.2\n"
        File.write(profile_path, profile.to_json)
        manifest = File.join(app_dir, "lib", "sample_shard", "shard.yml")
        File.write(manifest, "name: sample_shard\nversion: 1.4.3\n")
        changed = capture_result_within([frontend_bin, "--target-profile", profile_path, controller_path], env: env, chdir: app_dir)
        changed.status.exit_code.should eq(1)
        changed.error.should contain(%(Error: expected SampleShard::VERSION == 1.4.2, got "1.4.3"))
        File.write(manifest, "name: sample_shard\nversion: 1.4.2\n")
        restored = capture_result_within([frontend_bin, "--target-profile", profile_path, controller_path], env: env, chdir: app_dir)
        restored.should be_success

        # Introduce a real type error on line 7 and verify JSON diagnostic line numbers.
        File.write(controller_path, <<-CRYSTAL)
          require "ecr"
          require "../../lib/sample_shard/src/sample_shard/version"

          {% raise "expected SampleShard::VERSION == 1.4.2, got \#{SampleShard::VERSION}" unless SampleShard::VERSION == "1.4.2" %}

          class HomeController
            def greeting_count : Int32
              "wrong_type"
            end

            def index : String
              ECR.render("src/views/index.ecr")
            end
          end

          puts HomeController.new.index
          CRYSTAL

        failing = capture_result_within(
          [frontend_bin, "--error-format", "json", controller_path],
          env: {"CRYSTAL_PATH" => crystal_path},
          chdir: app_dir,
        )
        failing.status.success?.should be_false
        failing.status.exit_code.should eq(1)
        failing.error.should contain(%("line":7))
        failing.error.should contain("must return Int32")

        # Malformed ECR (`<%=` without closing `%>`) converts ECR::Lexer::SyntaxException
        # into a failed InProcessMacroStatus (exit 1) with template location and message,
        # then recovers cleanly when the template is fixed.
        File.write(controller_path, valid_controller_source)
        File.write(template_path, "<h1><%=")
        malformed_ecr = capture_result_within(
          [frontend_bin, "--error-format", "json", controller_path],
          env: {"CRYSTAL_PATH" => crystal_path},
          chdir: app_dir,
        )
        malformed_ecr.status.success?.should be_false
        malformed_ecr.status.exit_code.should eq(1)
        malformed_ecr.error.should contain("Error executing run")
        malformed_ecr.error.should contain("Syntax error in src/views/index.ecr:1:8")
        malformed_ecr.error.should contain("Unexpected end of file inside <%=")

        File.write(template_path, "<h1><%= SampleShard::VERSION %> - <%= greeting_count %></h1>\n")
        recovered_ecr = capture_result_within(
          [frontend_bin, "--error-format", "json", controller_path],
          env: {"CRYSTAL_PATH" => crystal_path},
          chdir: app_dir,
        )
        recovered_ecr.should be_success
        recovered_ecr.output.should contain(%("status":"ok"))

        # Missing ECR template returns exit code 1 with the full macro-run diagnostic.
        File.delete(template_path)
        missing_ecr = capture_result_within(
          [frontend_bin, "--error-format", "json", controller_path],
          env: {"CRYSTAL_PATH" => crystal_path},
          chdir: app_dir,
        )
        missing_ecr.status.success?.should be_false
        missing_ecr.status.exit_code.should eq(1)
        missing_ecr.error.should contain("Error executing run")
        missing_ecr.error.should contain("src/views/index.ecr")

        Dir.mkdir(template_path)
        directory = capture_result_within([frontend_bin, "--error-format", "json", controller_path], env: env, chdir: app_dir)
        directory.status.exit_code.should eq(1)
        directory.error.should contain("Error executing run (exit code: 1)")
        directory.error.should contain("src/views/index.ecr")
        directory.error.should contain(controller_path)
        directory.error.should contain(%("line":12))
        Dir.delete(template_path)
        File.write(template_path, "\xff")
        bad_template = capture_result_within([frontend_bin, controller_path], env: env, chdir: app_dir)
        bad_template.status.exit_code.should eq(1)
        bad_template.error.should contain("src/views/index.ecr: malformed UTF-8 source")
        File.write(template_path, "")
        capture_result_within([frontend_bin, controller_path], env: env, chdir: app_dir).should be_success
      end
    end

    context "at the boundary of two ECR arguments" do
      it "expands an empty template into an empty program" do
        with_tempfile("frontend-empty-template") do |app_dir|
          Dir.mkdir_p(app_dir)
          entry = File.join(app_dir, "entry.cr")
          File.write(File.join(app_dir, "empty.ecr"), "")
          File.write(entry, %q({{ run("ecr/process", "empty.ecr", "buffer") }}))
          result = capture_result_within([native_frontend, "--prelude=empty", entry],
            env: {"CRYSTAL_PATH" => File.expand_path("src")}, chdir: app_dir)
          result.should be_success
        end
      end
    end

    context "just past the boundary of the standard helper" do
      it "locates an arbitrary helper and both wrong ECR arities at their run calls" do
        with_tempfile("frontend-unsupported") do |app_dir|
          Dir.mkdir_p(app_dir)
          entry = File.join(app_dir, "entry.cr")
          File.write(File.join(app_dir, "helper.cr"), "puts 42")
          env = {"CRYSTAL_PATH" => File.expand_path("src")}
          [
            %q({{ run("./helper", "one", "two") }}),
            %q({{ run("ecr/process", "one") }}),
            %q({{ run("ecr/process", "one", "two", "three") }}),
          ].each do |call|
            File.write(entry, "\n\n#{call}\n")
            refused = capture_result_within([native_frontend, "--error-format", "json", entry], env: env, chdir: app_dir)
            refused.status.success?.should be_false
            refused.status.exit_code.should eq(1)
            refused.error.should contain("macro `run` is not supported in a frontend-only (without_llvm) compiler build")
            refused.error.should contain(entry)
            refused.error.should contain(%("line":3))
          end
        end
      end
    end
  end

  describe "#interpret_system" do
    it "reads one live top-level scalar with YAML tags and styles intact" do
      with_tempfile("frontend-version") do |app_dir|
        source_dir = File.join(app_dir, "source root")
        Dir.mkdir_p(source_dir)
        entry = File.join(app_dir, "entry.cr")
        manifest = File.join(app_dir, "shard.yml")
        env = {"CRYSTAL_PATH" => File.expand_path("src")}
        args = [native_frontend, "--no-color", entry]
        File.write(entry, <<-'CRYSTAL')
          {% begin %}
            {% version = `shards version "source root"`.strip %}
            {% raise "wrong version" unless version == "null" %}
          {% end %}
          CRYSTAL
        {"version: 'null'", "{'version': \"null\", name: sample}", "version: !!str null", "dependencies:\n  x:\n    version: 3\nversion: 'null'"}.each do |yaml|
          File.write(manifest, yaml)
          capture_result_within(args, env: env, chdir: app_dir).should be_success
        end
        missing = "cannot resolve shards version from shard.yml in source root"
        {"", "name: sample", "version:", "version: ''", "version: ~", "version: null", "version: Null", "version: NULL", "version: !!null 'null'"}.each do |yaml|
          File.write(manifest, yaml)
          response = capture_result_within(args, env: env, chdir: app_dir)
          response.status.exit_code.should eq(1)
          response.error.should contain(missing)
        end
        {
          "version: \xff"                    => "invalid shard.yml: malformed UTF-8 source",
          "version: 'null'\n'version': 3"    => "duplicate shard.yml key: version",
          "version: 'null'\nname: ["         => "invalid shard.yml",
          "version: [1]"                     => "invalid shard.yml: expected a scalar version",
          "version: 'null'\n---\nname: next" => "invalid shard.yml: expected one mapping",
        }.each do |yaml, message|
          File.write(manifest, yaml)
          response = capture_result_within(args, env: env, chdir: app_dir)
          response.status.exit_code.should eq(1)
          response.error.should contain(message)
        end
        File.write(manifest, "version: 'null'")
        Dir.delete(source_dir)
        response = capture_result_within(args, env: env, chdir: app_dir)
        response.status.exit_code.should eq(1)
        response.error.should contain(missing)
        Dir.mkdir(source_dir)
        capture_result_within(args, env: env, chdir: app_dir).should be_success
      end
    end

    context "at the boundary of a version command without arguments" do
      it "reads the current directory's version" do
        with_tempfile("frontend-current-version") do |app_dir|
          Dir.mkdir_p(app_dir)
          entry = File.join(app_dir, "entry.cr")
          File.write(File.join(app_dir, "shard.yml"), "version: 0")
          File.write(entry, %q({% raise "wrong version" unless `shards version`.strip == "0" %}))
          result = capture_result_within([native_frontend, "--prelude=empty", entry],
            env: {"CRYSTAL_PATH" => File.expand_path("src")}, chdir: app_dir)
          result.should be_success
        end
      end
    end

    context "just past the boundary of a resolvable version" do
      it "keeps an incomplete child manifest from inheriting the parent's version" do
        with_tempfile("frontend-shadow-version") do |app_dir|
          child = File.join(app_dir, "child")
          Dir.mkdir_p(child)
          entry = File.join(app_dir, "entry.cr")
          File.write(entry, %q({% raise "wrong version" unless `shards version child`.strip == "1" %}))
          File.write(File.join(app_dir, "shard.yml"), "version: 1")
          manifest = File.join(child, "shard.yml")
          File.write(manifest, "name: child\n")
          env = {"CRYSTAL_PATH" => File.expand_path("src")}
          args = [native_frontend, "--prelude=empty", "--no-color", entry]
          refused = capture_result_within(args, env: env, chdir: app_dir)
          refused.status.success?.should be_false
          refused.status.exit_code.should eq(1)
          refused.error.should contain("cannot resolve shards version from shard.yml in child")
          File.delete(manifest)
          capture_result_within(args, env: env, chdir: app_dir).should be_success
        end
      end
    end
  end
end

private struct FrontendSourceDiagnostic
  include JSON::Serializable

  getter file : String
  getter line : UInt32?
  getter column : UInt32
  getter message : String
end

private def check_frontend_source(entry : String, prelude : String = "empty") : Process::Result
  capture_result_within([native_frontend, "--no-color", "--error-format=json", "--prelude=#{prelude}", entry],
    env: {"CRYSTAL_PATH" => "#{File.dirname(entry)}:#{File.expand_path("src")}"})
end

private def frontend_source_errors(response : Process::Result) : Array(FrontendSourceDiagnostic)
  response.status.success?.should be_false
  response.status.exit_code.should eq(1)
  Array(FrontendSourceDiagnostic).from_json(response.error)
end

private FRONTEND_NESTING_ERROR = "syntax nesting too deep (exceeds 128)"

describe "Crystal::FrontendMain" do
  describe ".analyze" do
    it "accepts an empty file" do
      with_tempfile("empty-entry.cr") do |entry|
        File.write(entry, "")
        check_frontend_source(entry).should be_success
      end
    end

    context "at the boundary of a valid UTF-8 source" do
      it "accepts a four-byte code point inside a comment" do
        with_tempfile("unicode.cr") do |entry|
          File.write(entry, "# \u{10ffff}\ntrue\n")
          check_frontend_source(entry).should be_success
        end
      end
    end

    context "just past the boundary of readable entry bytes" do
      it "locates malformed source and accepts the repaired file" do
        with_tempfile("damaged-entry.cr") do |entry|
          absent = check_frontend_source(entry)
          absent.status.success?.should be_false
          absent.status.exit_code.should eq(1)
          absent.error.should eq("Error: file '#{entry}' does not exist\n")
          File.write(entry, "# \xff\n")
          error = frontend_source_errors(check_frontend_source(entry)).last
          error.message.should eq("malformed UTF-8 source")
          error.file.should eq(entry)
          error.line.should eq(1)
          error.column.should eq(1)
          File.write(entry, "true\n")
          check_frontend_source(entry).should be_success
        end
      end
    end
  end

  describe ".check_ast_depth" do
    it "checks an expression in the entry file" do
      with_tempfile("plain.cr") do |entry|
        File.write(entry, "true && true\n")
        check_frontend_source(entry).should be_success
      end
    end

    it "checks annotations on both ordinary and block parameters before normalization" do
      with_tempfile("parameters.cr") do |entry|
        {"x", "&block"}.each do |parameter|
          File.write(entry, "def observe(#{parameter})\nend\n")
          check_frontend_source(entry).should be_success
          prefix = "annotation Mark\nend\ndef observe(@[Mark("
          suffix = ")] #{parameter})\nend\n"
          # Expressions, Def, Arg and Annotation leave 124 nodes for the value.
          edge = prefix + "true && " * 123 + "true" + suffix
          File.write(entry, edge)
          check_frontend_source(entry).should be_success
          File.write(entry, prefix + "true && " * 124 + "true" + suffix)
          error = frontend_source_errors(check_frontend_source(entry)).last
          error.message.should eq(FRONTEND_NESTING_ERROR)
          error.file.should eq(entry)
          error.line.should eq(3)
          File.write(entry, edge)
          check_frontend_source(entry).should be_success
        end
      end
    end

    context "at the boundary of 128 entry nodes" do
      it "accepts the deepest expression" do
        with_tempfile("edge.cr") do |entry|
          File.write(entry, "true && " * 127 + "true\n")
          check_frontend_source(entry).should be_success
        end
      end
    end

    context "just past the boundary of entry syntax" do
      it "reports the first excessive node before a recursive walk" do
        with_tempfile("over.cr") do |entry|
          File.write(entry, "true && " * 128 + "true\n")
          refused = check_frontend_source(entry)
          refused.status.success?.should be_false
          error = frontend_source_errors(refused).last
          error.message.should eq(FRONTEND_NESTING_ERROR)
          error.file.should eq(entry)
          error.line.should eq(1)
          error.column.should be > 0
        end
      end
    end
  end
end

describe "Frontend required sources" do
  it "checks a required file and a prelude at the limit and diagnoses their first invalid inputs" do
    with_tempfile("entry.cr", "frontend_dep.cr") do |entry, dep|
      {"empty", "frontend_dep"}.each do |prelude|
        File.write(entry, prelude == "empty" ? %(require "./frontend_dep"\n) : "true\n")
        File.delete?(dep)
        missing = frontend_source_errors(check_frontend_source(entry, prelude))
        missing.last.message.should contain("can't find file")
        missing.last.file.should eq(entry)

        File.write(dep, "true && " * 127 + "true\n")
        check_frontend_source(entry, prelude).should be_success

        File.write(dep, "true && " * 128 + "true\n")
        excessive = frontend_source_errors(check_frontend_source(entry, prelude))
        excessive.first.file.should eq(entry)
        excessive.last.message.should eq(FRONTEND_NESTING_ERROR)
        excessive.last.file.should eq(dep)
        excessive.last.line.should eq(1)
        excessive.last.column.should be > 0

        File.write(dep, "# \xff\n")
        malformed = frontend_source_errors(check_frontend_source(entry, prelude))
        malformed.first.file.should eq(entry)
        malformed.last.file.should eq(dep)
        malformed.last.line.should eq(1)
        malformed.last.column.should eq(1)
        malformed.last.message.should eq("malformed UTF-8 source")

        File.write(dep, "true\n")
        check_frontend_source(entry, prelude).should be_success
      end
      File.write(entry, %(require "./frontend_dep"\n))
      File.write(dep, "true && " * 128 + "true\n")
      capture_result_within([crystal, "build", "--no-codegen", "--prelude=empty", entry]).should be_success
    end
  end
end

private def emitted_chain(operators : UInt8) : String
  <<-CRYSTAL
    macro emit_chain
      {% for term in 0...#{operators} %}true && {% end %}true
    end
    emit_chain
    CRYSTAL
end

describe "Crystal::Program" do
  describe "#parse_macro_source" do
    it "accepts an empty expansion" do
      with_tempfile("empty-macro.cr") do |entry|
        File.write(entry, "macro emit_nothing\nend\nemit_nothing\n")
        check_frontend_source(entry).should be_success
      end
    end

    it "checks generated bytes before lexing them and accepts a repaired expansion" do
      with_tempfile("generated.cr") do |entry|
        File.write(entry, %q[{{ "\xff".id }}])
        list_of_errors = frontend_source_errors(check_frontend_source(entry))
        list_of_errors.first.file.should eq(entry)
        list_of_errors.last.message.should eq("malformed UTF-8 source")
        File.write(entry, %q[{{ "true".id }}])
        check_frontend_source(entry).should be_success
      end
    end

    context "at the boundary of generated syntax" do
      it "accepts depth 128 after expansion" do
        with_tempfile("edge-macro.cr") do |entry|
          File.write(entry, emitted_chain(127_u8))
          check_frontend_source(entry).should be_success
        end
      end
    end

    context "just past the boundary of generated syntax" do
      it "identifies the invocation file and recovers after the expansion shrinks" do
        with_tempfile("deep-macro.cr") do |entry|
          File.write(entry, emitted_chain(128_u8))
          refused = check_frontend_source(entry)
          refused.status.success?.should be_false
          error = frontend_source_errors(refused).last
          error.file.should eq(entry)
          error.message.should eq(FRONTEND_NESTING_ERROR)
          capture_result_within([crystal, "build", "--no-codegen", "--prelude=empty", entry]).should be_success
          File.write(entry, emitted_chain(1_u8))
          check_frontend_source(entry).should be_success
        end
      end
    end
  end
end

private def frontend_with_limit(entry : String, flags : Array(String)) : Process::Result
  capture_result_within([native_frontend, "--no-color", "--prelude=empty", *flags, entry],
    env: {"CRYSTAL_PATH" => File.expand_path("src")})
end

describe "Crystal::FrontendMain" do
  describe ".run" do
    it "checks an entry without a cap and with a zero cap" do
      with_tempfile("uncapped.cr") do |entry|
        File.write(entry, "")
        frontend_with_limit(entry, [] of String).should be_success
        frontend_with_limit(entry, %w[--memory-limit 0]).should be_success
        frontend_with_limit(entry, %w[--memory-limit 0 --collector-off]).should be_success
        frontend_with_limit(entry, %w[--collector-off --memory-limit 0]).should be_success
      end
    end

    it "checks the selected target before enforcing the heap limit" do
      with_tempfile("target.cr") do |entry|
        File.write(entry, "true\n")
        refused_before_heap_limit(entry, %w[--target wasm32], "Invalid target triple: wasm32")
        refused_before_heap_limit(entry, %w[--target riscv64-unknown-linux-gnu], "unsupported target architecture: riscv64")
        frontend_with_limit(entry, %w[--target wasm32-unknown-wasi]).should be_success
      end
    end

    it "checks the profile and its effective target before enforcing the heap limit" do
      with_tempfile("entry.cr", "profile.json") do |entry, profile|
        File.write(entry, "true\n")
        settings = ["--target-profile", profile]
        refused_before_heap_limit(entry, settings, "cannot read target profile: #{profile}")
        File.write(profile, "{")
        refused_before_heap_limit(entry, settings, "invalid target profile: #{profile}")
        File.write(profile, Crystal::FrontendTargetProfile.new("riscv64-unknown-linux-gnu").to_json)
        refused_before_heap_limit(entry, settings, "unsupported target architecture: riscv64")
        repaired = [*settings, "--target", "wasm32-unknown-wasi"]
        frontend_with_limit(entry, ["--memory-limit", "1", *repaired]).status.exit_code.should eq(3)
        frontend_with_limit(entry, repaired).should be_success
      end
    end

    it "checks the entire warning filter before enforcing the heap limit" do
      with_tempfile("warning.cr") do |entry|
        File.write(entry, "true\n")
        refused_before_heap_limit(entry, ["--exclude-warnings", "src", "--exclude-warnings", ""],
          "warning exclusion path must not be empty")
        frontend_with_limit(entry, %w[--exclude-warnings src]).should be_success
      end
    end

    it "checks entry encoding before enforcing the heap limit" do
      with_tempfile("entry.cr") do |entry|
        File.write(entry, "# \xff\ntrue")
        cap = %w[--memory-limit 1 --error-format=json]
        error = frontend_source_errors(frontend_with_limit(entry, cap)).last
        error.file.should eq(entry)
        error.line.should eq(1)
        error.column.should eq(1)
        error.message.should eq("malformed UTF-8 source")
        File.write(entry, "# π\ntrue")
        frontend_with_limit(entry, cap).status.exit_code.should eq(3)
        frontend_with_limit(entry, [] of String).should be_success
      end
    end

    it "reports entry I/O errors and checks the same file after restoring read permission" do
      with_tempfile("unreadable.cr") do |entry|
        File.write(entry, "true\n")
        check_frontend_source(entry).should be_success
        {% unless flag?(:win32) %}
          begin
            File.chmod(entry, 0_u8)
            # A privileged runner may retain read access to a mode-zero file.
            unless File::Info.readable?(entry)
              denied = check_frontend_source(entry)
              denied.status.exit_code.should eq(1)
              denied.error.should eq("Error: cannot read file '#{entry}'\n")
            end
          ensure
            File.chmod(entry, 0o600_u16)
          end
        {% end %}
        check_frontend_source(entry).should be_success
        File.delete(entry)
        missing = check_frontend_source(entry)
        missing.status.exit_code.should eq(1)
        missing.error.should eq("Error: file '#{entry}' does not exist\n")
      end
    end

    context "at the boundary of the guest heap" do
      it "accepts the largest word with a ceiling one byte below it" do
        with_tempfile("max-limit.cr") do |entry|
          File.write(entry, "true\n")
          frontend_with_limit(entry, %w[--memory-limit 4294967295]).should be_success
          frontend_with_limit(entry, %w[--memory-limit 4294967295 --collector-off-below 4294967294]).should be_success
        end
      end

      it "checks the startup heap before loading a valid or missing prelude" do
        with_tempfile("startup-cap.cr") do |entry|
          File.write(entry, "1\n")
          {"empty", "absent_startup_prelude"}.each do |prelude|
            flags = ["--prelude=#{prelude}", "--memory-limit", "1"]
            result = frontend_with_limit(entry, flags)
            result.status.exit_code.should eq(3)
            result.error.should contain("Error: out of memory: the type check needs more than the memory limit (--memory-limit)")
          end
          frontend_with_limit(entry, %w[--memory-limit 0]).should be_success
          missing = frontend_with_limit(entry, %w[--memory-limit 0 --prelude=absent_startup_prelude])
          missing.status.exit_code.should eq(1)
          missing.error.should contain("can't find file 'absent_startup_prelude'")
          invalid = frontend_with_limit(entry, %w[--memory-limit 1 --collector-off-below 1])
          invalid.status.exit_code.should eq(1)
          invalid.error.should contain("below")
        end
      end

      it "rejects a large entry at startup under a one-byte cap" do
        with_tempfile("tiny-limit.cr") do |entry|
          File.write(entry, "true\n" * 20_000)
          response = frontend_with_limit(entry, %w[--memory-limit 1])
          response.status.exit_code.should eq(3)
          response.error.should contain("Error: out of memory: the type check needs more than the memory limit (--memory-limit)")
        end
      end

      it "admits the startup heap and stops a check that grows past its limit" do
        with_tempfile("entry.cr", "large.cr") do |entry, dependency|
          File.write(entry, %(require "./large"\n))
          flags = %w[--memory-limit 33554432]
          File.write(dependency, "true\n")
          frontend_with_limit(entry, flags).should be_success

          # Keep the entry and command fixed. The required source alone
          # now needs a contiguous allocation one byte larger than the cap.
          File.write(dependency, "#" + "x" * 33_554_432)
          response = frontend_with_limit(entry, flags)
          response.status.exit_code.should eq(3)
          response.error.should contain("Error: out of memory: the type check needs more than the memory limit (--memory-limit)")
          frontend_with_limit(entry, %w[--memory-limit 0]).should be_success
          File.write(dependency, "false\n")
          frontend_with_limit(entry, flags).should be_success
        end
      end
    end

    context "just past the boundary of the guest heap" do
      it "names the original missing, negative, oversized or malformed input" do
        missing = capture_result_within([native_frontend, "--memory-limit"])
        missing.status.success?.should be_false
        missing.status.exit_code.should eq(1)
        missing.error.should eq("Error: Missing option: --memory-limit\n")
        with_tempfile("rejected.cr") do |entry|
          File.write(entry, "true\n")
          {"-1", "4294967296", "", "NaN", "1G", "9223372036854775807", "-9223372036854775808", "9223372036854775808", "-9223372036854775809"}.each do |text|
            rejected = frontend_with_limit(entry, ["--memory-limit", text])
            rejected.status.exit_code.should eq(1)
            rejected.error.should eq("Error: memory_limit_bytes must be between 0 and 4294967295, got #{text}\n")
          end
        end
      end

      it "validates both options before installing a one-byte limit in either order" do
        with_tempfile("bad-ceiling.cr") do |entry|
          File.write(entry, "true\n")
          { %w[--memory-limit 1 --collector-off-below 1], %w[--collector-off-below 1 --memory-limit 1] }.each do |options|
            refused = frontend_with_limit(entry, options)
            refused.status.success?.should be_false
            refused.status.exit_code.should eq(1)
            refused.error.should eq("Error: Invalid --collector-off-below: 1 must be below --memory-limit 1, or the check runs out of memory before it collects\n")
          end
        end
      end
    end
  end
end

private struct FrontendProjectReport
  include JSON::Serializable

  @[JSON::Field(key: "status")]
  getter check_status : String
  getter target : String
  @[JSON::Field(key: "warnings")]
  getter warning_count : UInt32
end

private def project_report(response : Process::Result) : FrontendProjectReport
  response.should be_success
  report = FrontendProjectReport.from_json(response.output)
  report.check_status.should eq("ok")
  report
end

private def project_check(entry : String, list_of_options : Array(String), directory : String, crystal_path : String = File.expand_path("src")) : Process::Result
  capture_result_within([native_frontend, "--prelude=empty", "--no-color", "--error-format=json", *list_of_options, entry],
    chdir: directory, env: {"CRYSTAL_PATH" => crystal_path})
end

private def write_deprecated_call(path : String, module_name : String) : Nil
  Dir.mkdir_p(File.dirname(path))
  File.write(path, <<-CRYSTAL)
    module #{module_name}
      @[Deprecated("use current")]
      def self.legacy : Int32
        1
      end

      def self.value : Int32
        legacy
      end
    end
    CRYSTAL
end

describe "Crystal::FrontendMain project options" do
  describe ".run" do
    it "selects explicit, profile and host targets while preserving the recorded inputs" do
      with_tempfile("frontend-selected-target") do |directory|
        Dir.mkdir_p(directory)
        entry = File.join(directory, "entry.cr")
        File.write(entry, "true\n")
        host, _ = host_compiler_info
        project_report(project_check(entry, [] of String, directory)).target.should eq(host)

        profile_path = File.join(directory, "target.json")
        profile = Crystal::FrontendTargetProfile.new("amd64-unknown-linux-gnu", ["profile_flag"], {"printf probe" => "recorded\n"})
        File.write(profile_path, profile.to_json)
        File.write(entry, <<-'CRYSTAL')
          {% raise "missing flag" unless flag?(:profile_flag) %}
          {% raise "missing answer" unless `printf probe`.strip == "recorded" %}
          true
          CRYSTAL
        options = ["--target-profile", profile_path]
        project_report(project_check(entry, options, directory)).target.should eq("x86_64-unknown-linux-gnu")
        project_report(project_check(entry, [*options, "--target", "wasm32-wasip1"], directory)).target.should eq("wasm32-unknown-wasi")
      end
    end

    context "at the boundary of dependency warnings" do
      it "replaces both implicit roots, combines explicit exclusions and starts fresh again" do
        with_tempfile("frontend-warning-paths") do |raw_root|
          Dir.mkdir_p(raw_root)
          root = File.realpath(raw_root)
          directory = File.join(root, "app")
          external_lib = File.join(root, "vendor", "lib")
          write_deprecated_call(File.join(directory, "lib", "local.cr"), "LocalDep")
          write_deprecated_call(File.join(external_lib, "external.cr"), "ExternalDep")
          write_deprecated_call(File.join(directory, "src", "custom.cr"), "ProjectAPI")
          crystal_path = "#{File.expand_path("src")}:#{external_lib}"
          entry = File.join(directory, "entry.cr")
          libraries = <<-'CRYSTAL'
            require "./lib/local"
            require "external"
            LocalDep.value
            ExternalDep.value
            CRYSTAL
          File.write(entry, libraries)
          quiet = project_check(entry, [] of String, directory, crystal_path)
          project_report(quiet).warning_count.should eq(0_u32)
          quiet.error.should eq("")

          File.write(entry, "#{libraries}\nrequire \"./src/custom\"\nProjectAPI.value\n")
          defaults = project_check(entry, [] of String, directory, crystal_path)
          project_report(defaults).warning_count.should eq(1_u32)
          defaults.error.should contain("ProjectAPI.legacy")
          defaults.error.should_not contain("LocalDep.legacy")
          defaults.error.should_not contain("ExternalDep.legacy")

          explicit = project_check(entry, %w[--exclude-warnings src], directory, crystal_path)
          project_report(explicit).warning_count.should eq(2_u32)
          explicit.error.should contain("LocalDep.legacy")
          explicit.error.should contain("ExternalDep.legacy")
          explicit.error.should_not contain("ProjectAPI.legacy")

          both = project_check(entry, %w[--exclude-warnings src --exclude-warnings lib], directory, crystal_path)
          project_report(both).warning_count.should eq(1_u32)
          both.error.should contain("ExternalDep.legacy")
          both.error.should_not contain("LocalDep.legacy")
          both.error.should_not contain("ProjectAPI.legacy")
          fresh = project_check(entry, [] of String, directory, crystal_path)
          project_report(fresh).warning_count.should eq(1_u32)
          fresh.error.should eq(defaults.error)
        end
      end
    end

    context "just past the boundary of valid project options" do
      it "names absent flags and rejects an empty warning path or an incomplete target" do
        %w[--target --target-profile --exclude-warnings].each do |option|
          missing = capture_result_within([native_frontend, option])
          missing.status.success?.should be_false
          missing.status.exit_code.should eq(1)
          missing.error.should eq("Error: Missing option: #{option}\n")
        end
        with_tempfile("frontend-bad-option") do |directory|
          Dir.mkdir_p(directory)
          entry = File.join(directory, "entry.cr")
          File.write(entry, "true\n")
          empty = project_check(entry, ["--exclude-warnings", ""], directory)
          empty.status.success?.should be_false
          empty.status.exit_code.should eq(1)
          empty.error.should eq("Error: warning exclusion path must not be empty\n")
          incomplete = project_check(entry, %w[--target wasm32], directory)
          incomplete.status.success?.should be_false
          incomplete.status.exit_code.should eq(1)
          incomplete.error.should eq("Error: Invalid target triple: wasm32\n")
        end
      end

      it "reports unreadable and malformed profiles and recovers with a supported target" do
        with_tempfile("frontend-bad-profile") do |directory|
          Dir.mkdir_p(directory)
          entry = File.join(directory, "entry.cr")
          path = File.join(directory, "target.json")
          File.write(entry, "true\n")
          options = ["--target-profile", path]
          {path, directory}.each do |source|
            unreadable = project_check(entry, ["--target-profile", source], directory)
            unreadable.status.success?.should be_false
            unreadable.status.exit_code.should eq(1)
            unreadable.error.should eq("Error: cannot read target profile: #{source}\n")
          end
          {"{}", "{", "\xff"}.each do |bytes|
            File.write(path, bytes)
            invalid = project_check(entry, options, directory)
            invalid.status.success?.should be_false
            invalid.status.exit_code.should eq(1)
            invalid.error.should eq("Error: invalid target profile: #{path}\n")
          end
          File.write(path, Crystal::FrontendTargetProfile.new("riscv64-unknown-linux-gnu").to_json)
          unsupported = project_check(entry, options, directory)
          unsupported.status.success?.should be_false
          unsupported.status.exit_code.should eq(1)
          unsupported.error.should eq("Error: unsupported target architecture: riscv64\n")
          override = project_check(entry, [*options, "--target", "arm64-apple-darwin"], directory)
          project_report(override).target.should eq("aarch64-apple-darwin")
          File.write(path, Crystal::FrontendTargetProfile.new("wasm32-wasi").to_json)
          project_report(project_check(entry, options, directory)).target.should eq("wasm32-unknown-wasi")
        end
      end
    end
  end
end

private def compare_ecr_helper_diagnostics(entry : String) : Array(FrontendSourceDiagnostic)
  env = {"CRYSTAL_PATH" => File.expand_path("src")}
  directory = File.dirname(entry)
  # Native run compiles ecr/process.cr with the caller's prelude.
  # Its lexer uses the property macro from the standard prelude.
  flags = ["--no-color", entry]
  native = capture_result_within([crystal, "build", "--no-codegen", "--format=json", *flags], env: env, chdir: directory)
  native.error.should start_with("[")
  expected = frontend_source_errors(native)
  embedded = capture_result_within([native_frontend, "--error-format=json", *flags], env: env, chdir: directory)
  embedded.error.should start_with("[")
  actual = frontend_source_errors(embedded)
  actual.should eq(expected)
  actual
end

describe "Crystal::MacroInterpreter" do
  describe "#interpret_run" do
    it "returns the native ECR text for ordinary and newline-terminated templates" do
      with_tempfile("expose-ecr.cr", "visible.ecr") do |entry, template|
        File.write(entry, %q({% raise run("ecr/process", "visible.ecr", "buffer").stringify %}))
        {"hello", "hello\n"}.each do |content|
          File.write(template, content)
          diagnostic = compare_ecr_helper_diagnostics(entry).last
          diagnostic.file.should eq(entry)
          diagnostic.line.should eq(1_u32)
          diagnostic.message.should contain("hello")
        end
      end
    end

    context "at the boundary of an empty ECR input" do
      it "prints exactly the native helper's final newline" do
        with_tempfile("empty-ecr.cr", "blank.ecr") do |entry, template|
          File.write(template, "")
          File.write(entry, %q({% raise run("ecr/process", "blank.ecr", "buffer").stringify %}))
          diagnostic = compare_ecr_helper_diagnostics(entry).last
          diagnostic.file.should eq(entry)
          diagnostic.line.should eq(1_u32)
        end
      end
    end

    context "just past the boundary of a readable ECR input" do
      it "matches the native missing-file error for direct and nested calls and recovers" do
        with_tempfile("missing-ecr.cr", "unavailable.ecr") do |entry, template|
          call = %q({{ run("ecr/process", "unavailable.ecr", "buffer") }})
          {call, "macro render_example\n  #{call}\nend\nrender_example\n"}.each do |source|
            File.write(entry, source)
            frames = compare_ecr_helper_diagnostics(entry)
            frames.first.file.should eq(entry)
            frames.last.message.should contain("unavailable.ecr")
            frames.last.message.includes?("unavailable.ecr: Error opening").should be_false
          end
          File.write(entry, call)
          Dir.mkdir(template)
          env = {"CRYSTAL_PATH" => File.expand_path("src")}
          directory = File.dirname(entry)
          args = [native_frontend, "--prelude=empty", "--no-color", "--error-format=json", entry]
          failure = frontend_source_errors(capture_result_within(args, env: env, chdir: directory)).last
          failure.file.should eq(entry)
          failure.message.should contain("unavailable.ecr")
          Dir.delete(template)
          File.write(template, "")
          capture_result_within(args, env: env, chdir: directory).should be_success
        end
      end
    end
  end
end

private def refused_before_heap_limit(entry : String, list_of_settings : Array(String), message : String) : Nil
  cap = %w[--memory-limit 1]
  {cap + list_of_settings, list_of_settings + cap}.each do |args|
    result = frontend_with_limit(entry, args)
    result.status.exit_code.should eq(1)
    result.error.should eq("Error: #{message}\n")
  end
  frontend_with_limit(entry, cap).status.exit_code.should eq(3)
  frontend_with_limit(entry, [] of String).should be_success
end

private def program_with_missing_method(expansion : String) : String
  <<-CRYSTAL
    class MissingExample
      macro method_missing(call)
        #{expansion}
      end
    end

    MissingExample.new.answer
    CRYSTAL
end

private def macro_text_result(source : String) : Process::Result
  with_tempfile("generated.cr") do |entry|
    File.write(entry, source)
    capture_result_within([native_frontend, "--no-color", "--prelude=empty", entry])
  end
end

private def expect_malformed_macro_text(result : Process::Result, location : String) : Nil
  result.status.exit_code.should eq(1)
  result.output.should eq("")
  result.error.valid_encoding?.should be_true
  result.error.should contain("generated.cr:#{location}")
  result.error.should contain("Which expanded to:\n\n > 1 | \uFFFD\n")
  result.error.should contain("Error: malformed UTF-8 source")
end

describe "Crystal::ErrorFormat" do
  describe "#append_expanded_macro" do
    it "shows malformed inline macro output at the source location in text" do
      result = macro_text_result(%q[{{ "\xff".id }}])
      result.status.success?.should be_false
      expect_malformed_macro_text(result, "1:1")
    end

    context "at the boundary between valid and malformed output from a called macro" do
      it "preserves valid text and locates invalid bytes at the invocation" do
        valid = macro_text_result(<<-'CRYSTAL')
          macro g
            {{ "missing_call".id }}
          end
          g
          CRYSTAL
        valid.status.exit_code.should eq(1)
        valid.error.should contain(" > 1 | missing_call\n")
        valid.error.should contain("undefined local variable or method 'missing_call'")

        result = macro_text_result(<<-'CRYSTAL')
          macro g
            {{ "\xff".id }}
          end
          g
          CRYSTAL
        result.status.success?.should be_false
        result.error.should contain("expanding macro 'g'")
        expect_malformed_macro_text(result, "4:1")
      end
    end

    context "just past the boundary of valid method_missing output" do
      it "shows the malformed expansion at the macro definition in text" do
        result = macro_text_result(program_with_missing_method(%q[{{ "\xff".id }}]))
        result.status.success?.should be_false
        result.error.should contain("expanding macro 'method_missing'")
        expect_malformed_macro_text(result, "2:3")
      end
    end
  end
end

describe "Crystal::Type" do
  describe "#define_method_from_method_missing" do
    it "checks both an expression and a definition generated for the missing call" do
      with_tempfile("method_missing.cr") do |entry|
        {"true", "def answer\ntrue\nend"}.each do |expansion|
          File.write(entry, program_with_missing_method(expansion))
          check_frontend_source(entry).should be_success
        end
      end
    end

    context "at the boundary of the generated body" do
      it "accepts a generated method body with 128 levels" do
        with_tempfile("method_missing.cr") do |entry|
          expansion = "{% for n in 0...127 %}true && {% end %}true"
          File.write(entry, program_with_missing_method(expansion))
          check_frontend_source(entry).should be_success
        end
      end
    end

    context "just past the boundary of the generated body" do
      it "checks the generated bytes before choosing the parser and bounds the resulting body" do
        with_tempfile("method_missing.cr") do |entry|
          File.write(entry, program_with_missing_method(%q[{{ "\xff".id }}]))
          bad_bytes = check_frontend_source(entry)
          bad_bytes.status.success?.should be_false
          malformed = frontend_source_errors(bad_bytes).last
          malformed.message.should eq("malformed UTF-8 source")
          malformed.file.should eq(entry)
          expansion = "{% for n in 0...128 %}true && {% end %}true"
          File.write(entry, program_with_missing_method(expansion))
          too_deep = check_frontend_source(entry)
          too_deep.status.success?.should be_false
          excessive = frontend_source_errors(too_deep).last
          excessive.message.should eq(FRONTEND_NESTING_ERROR)
          excessive.file.should eq(entry)
          File.write(entry, program_with_missing_method("true"))
          check_frontend_source(entry).should be_success
        end
      end
    end
  end
end
