require "./spec_helper"

describe "`crystal build`" do
  it "keeps --link-flags on the application when compiling an ECR helper" do
    with_tempfile("ecr-bridge") do |directory|
      Dir.mkdir_p(directory)
      template = File.join(directory, "callback.ecr")
      File.write(template, "callback=<%= LibBridge.bridge %>")
      program = File.join(directory, "app.cr")
      File.write(program, <<-CRYSTAL)
        require "ecr"

        lib LibBridge
          fun bridge : Int32
        end

        fun app_callback : Int32
          42
        end

        puts ECR.render(#{template.inspect})
        CRYSTAL

      # A unique cache and a custom flag force a cold build of ecr/process.
      environment = {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache")}
      executable = File.join(directory, "app")
      bridge = "extern int app_callback(void);\nint bridge(void) { return app_callback(); }\n"
      with_temp_c_object_file(bridge, filename: "bridge") do |object|
        Process.capture_result(crystal, "build", "-Dbridge_spec", "--link-flags", Process.quote(object),
          "-o", executable, program, env: environment).should(be_success)
        Process.capture(executable).should eq("callback=42\n")
      end

      missing = File.join(directory, "missing-bridge.o")
      result = Process.capture_result(crystal, "build", "-Dbridge_spec", "--link-flags", Process.quote(missing),
        "-o", executable, program, env: environment)
      result.status.success?.should be_false
      result.error.should contain("missing-bridge.o")
    end
  end

  it "builds hello world with empty prelude" do
    with_temp_executable "hello-world" do |output_path|
      fixture = fixture_path("empty-hello-world.cr")

      # Build the program
      Process.capture_result(crystal, "build", "--prelude=empty", "-o", output_path, fixture)
        .should(be_success)

      File::Info.executable?(output_path).should be_true

      # Run the built program
      Process.capture_result(output_path)
        .should(be_success)
        .output.should(eq("hello world\n"))
    end
  end

  it "builds hello world in release mode" do
    with_temp_executable "hello-world-release" do |output_path|
      fixture = fixture_path("hello-world.cr")

      Process.capture_result(crystal, "build", "--release", "-o", output_path, fixture)
        .should(be_success)

      File::Info.executable?(output_path).should be_true

      Process.capture_result(output_path)
        .should(be_success)
        .output.should(eq("hello world\n"))
    end
  end

  it "syntax error" do
    Process.capture_result(crystal, "build", fixture_path("syntax-error.cr.txt"))
      .should(be_failure(1))
      .error.should(contain("Error: Unterminated string literal"))
  end

  # Fork CI builds each spec group from many files at once; a file that skips
  # the platform once ended the group there, so the files after it never ran.
  it "runs the files after one that skips itself with skip_file" do
    with_tempfile("skip-file-sources") do |directory|
      Dir.mkdir_p(directory)
      File.write(File.join(directory, "first.cr"), %(puts "first"\n))
      File.write(File.join(directory, "skipping.cr"), %(puts "skipping"\n{% skip_file %}\nputs "skipped"\n))
      File.write(File.join(directory, "last.cr"), %(puts "last"\n))

      capture_result_within([crystal, "build", "first.cr", "skipping.cr", "last.cr", "-o", "app"],
        env: {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache")}, chdir: directory)
        .should(be_success)

      Process.capture_result(File.join(directory, "app"))
        .should(be_success)
        .output.should(eq("first\nskipping\nlast\n"))
    end
  end

  it "semantic error" do
    Process.capture_result(crystal, "build", fixture_path("semantic-error.cr"))
      .should(be_failure(1))
      .error.should(contain("Error: undefined method 'frobulate' for Int32"))
  end
end
