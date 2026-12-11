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
  it "processes stdlib ECR templates in-process and resolves `shards version` from shard.yml without LLVM" do
    with_tempfile("crystal-frontend-bin", "amber-like-fixture") do |frontend_bin, app_dir|
      build_native_frontend(frontend_bin)

      shard_src_dir = File.join(app_dir, "lib", "sample_shard", "src", "sample_shard")
      views_dir = File.join(app_dir, "src", "views")
      controllers_dir = File.join(app_dir, "src", "controllers")
      Dir.mkdir_p(shard_src_dir)
      Dir.mkdir_p(views_dir)
      Dir.mkdir_p(controllers_dir)

      File.write(File.join(app_dir, "lib", "sample_shard", "shard.yml"), "name: sample_shard\nversion: 1.4.2\n")
      File.write(File.join(shard_src_dir, "version.cr"), <<-CRYSTAL)
        module SampleShard
          VERSION = {{ `shards version #{__DIR__}`.strip.stringify }}
        end
        CRYSTAL

      File.write(File.join(views_dir, "index.ecr"), "<h1><%= SampleShard::VERSION %> - <%= greeting_count %></h1>\n")

      controller_path = File.join(controllers_dir, "home_controller.cr")
      File.write(controller_path, <<-CRYSTAL)
        require "ecr"
        require "../../lib/sample_shard/src/sample_shard/version"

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

      crystal_path = "#{File.expand_path("src")}:#{File.join(app_dir, "lib")}"
      clean = capture_result_within(
        [frontend_bin, "--error-format", "json", controller_path],
        env: {"CRYSTAL_PATH" => crystal_path},
        chdir: app_dir,
      )
      clean.should be_success
      clean.output.should contain(%("status":"ok"))
      clean.output.should contain(%("warnings":0))

      # Introduce a real type error on line 6 and verify JSON diagnostic line numbers.
      File.write(controller_path, <<-CRYSTAL)
        require "ecr"
        require "../../lib/sample_shard/src/sample_shard/version"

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
      failing.error.should contain(%("line":5))
      failing.error.should contain("must return Int32")

      # Refuses missing ECR template cleanly with exit code 1 instead of crashing.
      File.write(controller_path, <<-CRYSTAL)
        require "ecr"
        require "../../lib/sample_shard/src/sample_shard/version"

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
      File.delete(File.join(views_dir, "index.ecr"))
      missing_ecr = capture_result_within(
        [frontend_bin, "--error-format", "json", controller_path],
        env: {"CRYSTAL_PATH" => crystal_path},
        chdir: app_dir,
      )
      missing_ecr.status.success?.should be_false
      missing_ecr.error.should contain("Error executing run")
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
