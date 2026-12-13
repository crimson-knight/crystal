require "./spec_helper"

private def host_compiler_info : {String, String}
  version_output = capture_result_within([crystal, "--version"]).output
  target = version_output[/Default target:\s*(\S+)/, 1]? || "aarch64-apple-darwin"
  llvm_version = version_output[/LLVM:\s*(\S+)/, 1]? || "21.1.8"
  {target, llvm_version}
end

private def build_native_frontend(output_path : String) : Nil
  stdlib_src = File.expand_path("src")
  target, llvm_version = host_compiler_info
  env = {
    "CRYSTAL_PATH"                => stdlib_src,
    "CRYSTAL_CONFIG_TARGET"       => target,
    "CRYSTAL_CONFIG_LLVM_VERSION" => llvm_version,
    "CRYSTAL_CONFIG_PATH"         => stdlib_src,
  }
  result = capture_result_within([
    crystal, "build", "src/compiler/frontend_main.cr",
    "-o", output_path,
    "-Dwithout_llvm",
  ], env: env)
  result.should be_success
end

describe "LLVM-free frontend (`src/compiler/frontend_main.cr` and `frontend_reactor.cr`)" do
  it "processes stdlib ECR templates in-process, resolves the nearest shard.yml version, and handles malformed and missing ECR cleanly" do
    with_tempfile("crystal-frontend-bin", "amber-like-fixture") do |frontend_bin, app_dir|
      build_native_frontend(frontend_bin)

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
      manifest = File.join(app_dir, "lib", "sample_shard", "shard.yml")
      File.write(manifest, "name: sample_shard\nversion: 1.4.3\n")
      changed = capture_result_within([frontend_bin, "--target-profile", profile_path, controller_path], env: env, chdir: app_dir)
      changed.status.exit_code.should eq(1)
      changed.error.should contain(%(Error: expected SampleShard::VERSION == 1.4.2, got "1.4.3"))
      File.write(manifest, "name: sample_shard\nversion: 1.4.2\n")
      restored = capture_result_within([frontend_bin, "--target-profile", profile_path, controller_path], env: env, chdir: app_dir)
      restored.should be_success

      # Introduce a real type error on line 8 and verify JSON diagnostic line numbers.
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
    end
  end

  it "enforces --memory-limit boundaries (-1, 0, 1 OOM exit 3, UInt32::MAX, 4 GiB) and required-file MAX_AST_DEPTH on cold checks" do
    with_tempfile("crystal-frontend-limits-bin", "limits-fixture") do |frontend_bin, work_dir|
      build_native_frontend(frontend_bin)
      Dir.mkdir_p(work_dir)

      entry_path = File.join(work_dir, "entry.cr")
      deep_path = File.join(work_dir, "deep.cr")
      File.write(entry_path, "require \"./deep\"\n")
      File.write(deep_path, "#{Array.new(128, "true").join(" && ")}\n")

      env = {"CRYSTAL_PATH" => File.expand_path("src")}

      {"9223372036854775807", "-9223372036854775808", "9223372036854775808", "-9223372036854775809", "", "NaN"}.each do |invalid|
        rejected = capture_result_within([frontend_bin, "--prelude=empty", "--memory-limit", invalid, entry_path], env: env)
        rejected.status.exit_code.should eq(1)
        rejected.error.should eq("Error: memory_limit_bytes must be between 0 and 4294967295, got #{invalid}\n")
      end

      # Below smallest valid (--memory-limit -1): exit 1 with exact range message.
      below = capture_result_within(
        [frontend_bin, "--prelude=empty", "--memory-limit", "-1", entry_path],
        env: env,
      )
      below.status.exit_code.should eq(1)
      below.error.should contain("memory_limit_bytes must be between 0 and 4294967295, got -1")

      # Above largest valid (--memory-limit 4294967296): exit 1 with exact range message.
      above = capture_result_within(
        [frontend_bin, "--prelude=empty", "--memory-limit", "4294967296", entry_path],
        env: env,
      )
      above.status.exit_code.should eq(1)
      above.error.should contain("memory_limit_bytes must be between 0 and 4294967295, got 4294967296")

      # Smallest valid (--memory-limit 0) and largest valid (--memory-limit 4294967295) both pass;
      # entry.cr also exercises a required file at exact MAX_AST_DEPTH (128).
      zero_limit = capture_result_within(
        [frontend_bin, "--prelude=empty", "--error-format", "json", "--memory-limit", "0", entry_path],
        env: env,
      )
      zero_limit.status.exit_code.should eq(0)
      zero_limit.output.should contain(%("status":"ok"))

      max_limit = capture_result_within(
        [frontend_bin, "--prelude=empty", "--error-format", "json", "--memory-limit", "4294967295", entry_path],
        env: env,
      )
      max_limit.status.exit_code.should eq(0)
      max_limit.output.should contain(%("status":"ok"))

      # Smallest positive cap (--memory-limit 1) triggers the OOM handler and exits with status 3.
      oom = capture_result_within(
        [frontend_bin, "--prelude=empty", "--memory-limit", "1", entry_path],
        env: env,
      )
      oom.status.exit_code.should eq(3)
      oom.error.should contain("Error: out of memory: the type check needs more than the memory limit (--memory-limit)")

      # Required file one step deeper than MAX_AST_DEPTH (129 nodes) fails cold check with exact message.
      File.write(deep_path, "#{Array.new(129, "true").join(" && ")}\n")
      too_deep = capture_result_within(
        [frontend_bin, "--prelude=empty", "--error-format", "json", entry_path],
        env: env,
      )
      too_deep.status.exit_code.should eq(1)
      too_deep.error.should contain("syntax nesting too deep (exceeds 128)")
      too_deep.error.should contain("deep.cr")
    end
  end

  it "excludes warnings under lib/ and /lib CRYSTAL_PATH entries by default and replaces the default when --exclude-warnings is passed" do
    with_tempfile("crystal-frontend-warnings-bin", "warnings-fixture") do |frontend_bin, raw_root_dir|
      build_native_frontend(frontend_bin)
      Dir.mkdir_p(raw_root_dir)
      root_dir = File.realpath(raw_root_dir)

      app_dir = File.join(root_dir, "app")
      local_lib_dep_dir = File.join(app_dir, "lib", "local_dep")
      custom_warn_dir = File.join(app_dir, "src", "custom_warn")
      ext_lib_dir = File.join(root_dir, "external_shards", "lib")
      ext_dep_dir = File.join(ext_lib_dir, "ext_dep")

      Dir.mkdir_p(local_lib_dep_dir)
      Dir.mkdir_p(custom_warn_dir)
      Dir.mkdir_p(ext_dep_dir)

      File.write(File.join(local_lib_dep_dir, "old_api.cr"), <<-CRYSTAL)
        module LocalDep
          @[Deprecated("use modern_local")]
          def self.legacy_local : Int32
            1
          end

          def self.current_value : Int32
            legacy_local
          end
        end
        CRYSTAL

      File.write(File.join(ext_dep_dir, "old_api.cr"), <<-CRYSTAL)
        module ExtDep
          @[Deprecated("use modern_ext")]
          def self.legacy_ext : Int32
            2
          end

          def self.current_value : Int32
            legacy_ext
          end
        end
        CRYSTAL

      File.write(File.join(custom_warn_dir, "helper.cr"), <<-CRYSTAL)
        module CustomWarn
          @[Deprecated("use modern_custom")]
          def self.legacy_custom : Int32
            3
          end

          def self.current_value : Int32
            legacy_custom
          end
        end
        CRYSTAL

      File.write(File.join(app_dir, "src", "lib_only.cr"), <<-CRYSTAL)
        require "../lib/local_dep/old_api"
        require "ext_dep/old_api"

        LocalDep.current_value + ExtDep.current_value
        CRYSTAL

      File.write(File.join(app_dir, "src", "all_three.cr"), <<-CRYSTAL)
        require "../lib/local_dep/old_api"
        require "ext_dep/old_api"
        require "./custom_warn/helper"

        LocalDep.current_value + ExtDep.current_value + CustomWarn.current_value
        CRYSTAL

      env = {"CRYSTAL_PATH" => "#{File.expand_path("src")}:#{ext_lib_dir}"}

      # Default (no --exclude-warnings): both ./lib and the external /lib CRYSTAL_PATH entry are excluded.
      default_lib_only = capture_result_within(
        [frontend_bin, "--prelude=empty", "--no-color", "--error-format", "json", "src/lib_only.cr"],
        env: env,
        chdir: app_dir,
      )
      default_lib_only.status.exit_code.should eq(0)
      default_lib_only.output.should contain(%("warnings":0))
      default_lib_only.error.should eq("")

      # With a third warning under src/custom_warn, default mode reports only CustomWarn (warnings: 1).
      default_all_three = capture_result_within(
        [frontend_bin, "--prelude=empty", "--no-color", "--error-format", "json", "src/all_three.cr"],
        env: env,
        chdir: app_dir,
      )
      default_all_three.status.exit_code.should eq(0)
      default_all_three.output.should contain(%("warnings":1))
      default_all_three.error.should contain("CustomWarn.legacy_custom")
      default_all_three.error.should_not contain("LocalDep.legacy_local")
      default_all_three.error.should_not contain("ExtDep.legacy_ext")

      # Explicit --exclude-warnings replaces default lib/ exclusion: src/custom_warn is suppressed
      # while warnings from both ./lib and the /lib CRYSTAL_PATH entry surface (warnings: 2).
      override_all_three = capture_result_within(
        [frontend_bin, "--prelude=empty", "--no-color", "--error-format", "json", "--exclude-warnings", "src/custom_warn", "src/all_three.cr"],
        env: env,
        chdir: app_dir,
      )
      override_all_three.status.exit_code.should eq(0)
      override_all_three.output.should contain(%("warnings":2))
      override_all_three.error.should contain("LocalDep.legacy_local")
      override_all_three.error.should contain("ExtDep.legacy_ext")
      override_all_three.error.should_not contain("CustomWarn.legacy_custom")
    end
  end

  it "type-checks both frontend_main.cr and frontend_reactor.cr for wasm32-wasi with zero warnings" do
    _, llvm_version = host_compiler_info
    env = {
      "CRYSTAL_PATH"                => File.expand_path("src"),
      "CRYSTAL_CONFIG_TARGET"       => "wasm32-unknown-wasi",
      "CRYSTAL_CONFIG_LLVM_VERSION" => llvm_version,
      "CRYSTAL_CONFIG_PATH"         => "/stdlib",
    }

    main_check = capture_result_within([
      crystal, "build", "--no-codegen", "--error-on-warnings",
      "--target", "wasm32-wasi",
      "-Dwithout_mt", "-Dwithout_llvm", "-Dfrontend_no_fibers",
      "-Dwithout_iconv", "-Dwithout_openssl", "-Dwithout_zlib",
      "src/compiler/frontend_main.cr",
    ], env: env)
    main_check.should be_success

    reactor_check = capture_result_within([
      crystal, "build", "--no-codegen", "--error-on-warnings",
      "--target", "wasm32-wasi",
      "-Dwithout_mt", "-Dwithout_llvm", "-Dfrontend_no_fibers", "-Dwithout_main",
      "-Dwithout_iconv", "-Dwithout_openssl", "-Dwithout_zlib",
      "src/compiler/frontend_reactor.cr",
    ], env: env)
    reactor_check.should be_success
  end
end

# All cases below use a single native executable in this spec run's private
# temporary directory. Each invocation starts a new frontend process.
private def invoke_frontend(list_of_arguments : Array(String)) : Process::Result
  binary = File.join(SPEC_TEMPFILE_PATH, "frontend-boundary")
  unless File.file?(binary)
    Dir.mkdir_p(SPEC_TEMPFILE_PATH)
    build_native_frontend(binary)
  end
  capture_result_within([binary, "--no-color", "--prelude=empty", "--error-format=json"] + list_of_arguments,
    env: {"CRYSTAL_PATH" => File.expand_path("src")})
end

describe "Crystal::FrontendMain" do
  describe ".run" do
    it "accepts one entry file" do
      with_tempfile("entry.cr") do |entry|
        File.write(entry, "1\n")
        result = invoke_frontend([entry])
        result.should be_success
        result.output.should contain(%("status":"ok"))
      end
    end

    context "at the boundary of an empty program" do
      it "checks a zero-byte file with a zero heap cap" do
        with_tempfile("empty.cr") do |entry|
          File.write(entry, "")
          result = invoke_frontend(["--memory-limit", "0", entry])
          result.should be_success
          result.output.should contain(%("warnings":0))
        end
      end
    end

    context "just past the boundary of one input file" do
      it "rejects missing and extra filenames before reading either file" do
        {[] of String, ["one.cr", "two.cr"]}.each do |arguments|
          result = invoke_frontend(arguments)
          result.status.success?.should be_false
          result.status.exit_code.should eq(1)
          result.error.should contain("Usage: crystal-frontend")
        end
      end
    end
  end

  describe ".analyze" do
    it "uses the requested target in its success report" do
      with_tempfile("target.cr") do |entry|
        File.write(entry, "1\n")
        result = invoke_frontend(["--target", "wasm32-unknown-wasi", entry])
        result.should be_success
        result.output.should contain(%("target":"wasm32-unknown-wasi"))
      end
    end

    context "at the boundary of syntax depth" do
      it "accepts 128 nested nodes in the entry file" do
        with_tempfile("edge.cr") do |entry|
          File.write(entry, "true && " * 127 + "true\n")
          invoke_frontend([entry]).should be_success
        end
      end
    end

    context "just past the boundary of syntax depth" do
      it "reports the offending entry when the root reaches depth 129" do
        with_tempfile("over.cr") do |entry|
          File.write(entry, "true && " * 128 + "true\n")
          result = invoke_frontend([entry])
          result.status.success?.should be_false
          result.status.exit_code.should eq(1)
          result.error.should contain("syntax nesting too deep (exceeds 128)")
          result.error.should contain("over.cr")
        end
      end
    end
  end
end
