require "./spec_helper"

# A straight-through build (`--straight-through`, `CRYSTAL_STRAIGHT_THROUGH=1`)
# through the command line. Every command runs with a cache directory and a
# temporary directory of its own under *directory*, so a spec can see what
# the build left in either.
private def environment_in(directory : String, **variables) : Hash(String, String?)
  temporary_directory = File.join(directory, "tmp")
  Dir.mkdir_p(temporary_directory)
  environment = {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache"), "TMPDIR" => temporary_directory} of String => String?
  variables.each { |name, value| environment[name.to_s] = value }
  environment
end

# The throwaway directories of straight-through builds left in the temporary
# directory of *directory*.
private def throwaway_directories_left_in(directory : String) : Array(String)
  Dir.children(File.join(directory, "tmp")).select(&.starts_with?("crystal-straight-through-")).sort!
end

private def cache_entries_in(directory : String) : Array(String)
  cache_directory = File.join(directory, "cache")
  Dir.exists?(cache_directory) ? Dir.children(cache_directory) : [] of String
end

describe "`crystal build --straight-through`" do
  it "builds the program, and leaves no cache entry and no throwaway directory" do
    with_tempfile("straight-through-option") do |directory|
      executable = File.join(directory, "hello")
      Process.capture_result(crystal, "build", "--straight-through", "-o", executable, fixture_path("hello-world.cr"),
        env: environment_in(directory)).should(be_success)

      Process.capture(executable).should eq("hello world\n")
      File.exists?("#{executable}.bc").should be_false
      cache_entries_in(directory).should be_empty
      throwaway_directories_left_in(directory).should be_empty
    end
  end

  it "takes CRYSTAL_STRAIGHT_THROUGH=1, and builds as usual with it empty or 0" do
    with_tempfile("straight-through-variable") do |directory|
      executable = File.join(directory, "hello")
      Process.capture_result(crystal, "build", "-o", executable, fixture_path("hello-world.cr"),
        env: environment_in(directory, CRYSTAL_STRAIGHT_THROUGH: "1")).should(be_success)
      Process.capture(executable).should eq("hello world\n")
      cache_entries_in(directory).should be_empty
      throwaway_directories_left_in(directory).should be_empty

      {"", "0"}.each do |value|
        Process.capture_result(crystal, "build", "-o", executable, fixture_path("hello-world.cr"),
          env: environment_in(directory, CRYSTAL_STRAIGHT_THROUGH: value)).should(be_success)
        cache_entries_in(directory).should_not be_empty
        FileUtils.rm_rf(File.join(directory, "cache"))
      end
    end
  end

  it "refuses a CRYSTAL_STRAIGHT_THROUGH value other than 1, 0 or empty" do
    with_tempfile("straight-through-bad-value") do |directory|
      {"yes", "true", "2", " 1"}.each do |value|
        Process.capture_result(crystal, "build", "-o", File.join(directory, "hello"), fixture_path("hello-world.cr"),
          env: environment_in(directory, CRYSTAL_STRAIGHT_THROUGH: value))
          .should(be_failure(1))
          .error.should(contain("CRYSTAL_STRAIGHT_THROUGH must be 1, 0 or empty, got #{value.inspect}"))
      end
      cache_entries_in(directory).should be_empty
    end
  end

  it "refuses --incremental with --straight-through, and with CRYSTAL_STRAIGHT_THROUGH=1" do
    with_tempfile("straight-through-incremental") do |directory|
      Process.capture_result(crystal, "build", "--straight-through", "--incremental", "-o", File.join(directory, "hello"), fixture_path("hello-world.cr"),
        env: environment_in(directory))
        .should(be_failure(1))
        .error.should(contain("--straight-through and --incremental are mutually exclusive"))

      Process.capture_result(crystal, "build", "--incremental", "-o", File.join(directory, "hello"), fixture_path("hello-world.cr"),
        env: environment_in(directory, CRYSTAL_STRAIGHT_THROUGH: "1"))
        .should(be_failure(1))
        .error.should(contain("CRYSTAL_STRAIGHT_THROUGH=1 and --incremental are mutually exclusive"))
    end
  end

  describe "#emit" do
    it "writes a cached object to the exact file and refuses a directory there" do
      with_tempfile("cached-object") do |directory|
        executable = File.join(directory, "hello")
        object_path = executable + {{ flag?(:win32) ? ".obj" : ".o" }}
        environment = environment_in(directory, CRYSTAL_NO_CACHE: "0", CRYSTAL_STRAIGHT_THROUGH: "0")
        list_of_arguments = [crystal, "build", "--prelude=empty", "--emit", "obj", "-o", executable, fixture_path("empty-hello-world.cr")]

        Process.capture_result(list_of_arguments, env: environment).should(be_success)
        object_bytes = File.read(object_path)
        object_bytes.should_not be_empty
        cache_entries_in(directory).should_not be_empty

        File.write(object_path, "stale")
        Process.capture_result(list_of_arguments, env: environment).should(be_success)
        File.read(object_path).should eq(object_bytes)

        File.delete(object_path)
        Dir.mkdir_p(object_path)
        Dir.children(object_path).should be_empty
        error = Process.capture_result(list_of_arguments, env: environment)
          .should(be_failure(1))
          .error
        error.should contain("Could not write output file '#{object_path}': ")
        error.should contain("#{object_path}': Is a directory") unless {{ flag?(:win32) }}
        Dir.children(object_path).should be_empty
      end
    end

    it "emits bitcode alone without a cache" do
      with_tempfile("bitcode-only") do |directory|
        executable = File.join(directory, "hello")
        Process.capture_result(crystal, "build", "--no-cache", "--prelude=empty", "--emit", "llvm-bc",
          "-o", executable, fixture_path("empty-hello-world.cr"), env: environment_in(directory)).should(be_success)
        File.size("#{executable}.bc").should be > 0
        File.exists?("#{executable}.ll").should be_false
      end
    end

    context "at the boundary" do
      {"--no-cache", "--straight-through"}.each do |mode|
        it "emits the cached build's unoptimized bitcode with #{mode}" do
          with_tempfile("emit-bitcode") do |directory|
            fixture = fixture_path("empty-hello-world.cr")
            cached = File.join(directory, "cached")
            uncached = File.join(directory, "uncached")
            environment = environment_in(directory, CRYSTAL_NO_CACHE: "0", CRYSTAL_STRAIGHT_THROUGH: "0")
            Process.capture_result(crystal, "build", "--prelude=empty", "--release", "--no-debug",
              "--emit", "llvm-bc", "-o", cached, fixture, env: environment).should(be_success)
            bitcode = File.read("#{cached}.bc")
            bitcode.should_not be_empty

            clean = File.join(directory, "clean")
            Process.capture_result(crystal, "build", "--prelude=empty", "--release", "--no-debug", mode,
              "--emit", "llvm-bc,llvm-ir", "-o", uncached, fixture, env: environment_in(clean)).should(be_success)
            File.read("#{uncached}.bc").should eq(bitcode)
            File.read("#{uncached}.ll").should contain("define")
            Process.capture(uncached).should eq("hello world\n")
            if mode == "--straight-through"
              cache_entries_in(clean).should be_empty
              throwaway_directories_left_in(clean).should be_empty
            end
          end
        end
      end
    end

    context "just past the boundary" do
      {[] of String, ["--no-cache"], ["--straight-through"], ["--cross-compile"]}.each do |options|
        name = options.first? || "a cached build"
        it "fails with the system's reason when a directory is at the bitcode path, with #{name}" do
          with_tempfile("bitcode-directory") do |directory|
            executable = File.join(directory, "hello")
            Dir.mkdir_p("#{executable}.bc")
            environment = environment_in(directory, CRYSTAL_NO_CACHE: "0", CRYSTAL_STRAIGHT_THROUGH: "0")
            arguments = ["build"] + options + ["--prelude=empty", "--emit", "llvm-bc", "-o", executable, fixture_path("empty-hello-world.cr")]
            error = Process.capture_result([crystal] + arguments, env: environment)
              .should(be_failure(1))
              .error
            error.should contain("Could not write output file '#{executable}.bc': ")
            error.should contain("#{executable}.bc': Is a directory") unless {{ flag?(:win32) }}
            Dir.children("#{executable}.bc").should be_empty
            throwaway_directories_left_in(directory).should be_empty
          end
        end
      end

      {% unless flag?(:win32) %}
        {"--no-cache", "--straight-through"}.each do |mode|
          it "fails with the system's reason when the bitcode cannot be written whole, with #{mode}" do
            with_tempfile("bitcode-too-large") do |directory|
              executable = File.join(directory, "hello")
              # A file size limit of one block stands in for a full drive: with
              # SIGXFSZ ignored, the write fails with EFBIG.
              arguments = ["build", mode, "--prelude=empty", "--emit", "llvm-bc", "-o", executable, fixture_path("empty-hello-world.cr")]
              result = Process.capture_result(["/bin/sh", "-c", %(trap "" XFSZ; ulimit -f 1; exec "$0" "$@"), crystal] + arguments,
                env: environment_in(directory))
              result.should be_failure(1)
              result.error.should contain("Could not write output file '#{executable}.bc': ")
              result.error.should contain("File too large")
              throwaway_directories_left_in(directory).should be_empty
            end
          end
        end
      {% end %}
    end
  end

  it "leaves no throwaway directory after a syntax error, a type error or a link failure" do
    with_tempfile("straight-through-failures") do |directory|
      Dir.mkdir_p(directory)
      syntax_error = File.join(directory, "syntax_error.cr")
      File.write(syntax_error, "def broken(\n")

      {
        {syntax_error, [] of String},
        {fixture_path("semantic-error.cr"), [] of String},
        {fixture_path("hello-world.cr"), ["--link-flags", "-lcrystal_straight_through_missing_library"]},
      }.each do |(program, list_of_extra_arguments)|
        result = Process.capture_result([crystal, "build", "--straight-through"] + list_of_extra_arguments + ["-o", File.join(directory, "program"), program],
          env: environment_in(directory))
        result.status.success?.should be_false
        throwaway_directories_left_in(directory).should be_empty
      end
      cache_entries_in(directory).should be_empty
    end
  end

  {% unless flag?(:win32) %}
    {Signal::TERM, Signal::INT, Signal::HUP}.each do |signal|
      it "leaves no throwaway directory when SIG#{signal} stops the build, and ends as the signal does" do
        with_tempfile("straight-through-#{signal}") do |directory|
          process = Process.new(crystal, ["build", "--release", "--straight-through", "-o", File.join(directory, "program"), fixture_path("multi-type.cr")],
            env: environment_in(directory), output: Process::Redirect::Close, error: Process::Redirect::Close)

          # The directory is created before the source is parsed; the release
          # build runs for seconds after that.
          deadline = Time.instant + 60.seconds
          while throwaway_directories_left_in(directory).empty? && Time.instant < deadline
            sleep 10.milliseconds
          end
          throwaway_directories_left_in(directory).should_not be_empty

          process.signal(signal)
          status = process.wait
          status.signal_exit?.should be_true
          status.exit_signal?.should eq(signal)
          throwaway_directories_left_in(directory).should be_empty
        end
      end
    end
  {% end %}

  {% unless flag?(:win32) %}
    it "goes on after a SIGHUP when it was started with SIGHUP ignored, as under nohup" do
      with_tempfile("straight-through-nohup") do |directory|
        executable = File.join(directory, "program")
        # `exec` keeps the ignored signal for the compiler.
        process = Process.new("/bin/sh", ["-c", %(trap "" HUP; exec "$0" "$@"), crystal, "build", "--release", "--straight-through", "-o", executable, fixture_path("multi-type.cr")],
          env: environment_in(directory), output: Process::Redirect::Close, error: Process::Redirect::Close)

        deadline = Time.instant + 60.seconds
        while throwaway_directories_left_in(directory).empty? && Time.instant < deadline
          sleep 10.milliseconds
        end
        throwaway_directories_left_in(directory).should_not be_empty

        process.signal(Signal::HUP)
        process.wait.should be_success
        File.exists?(executable).should be_true
        throwaway_directories_left_in(directory).should be_empty
      end
    end
  {% end %}

  it "deletes throwaway directories older than a day when it starts, and keeps newer ones" do
    with_tempfile("straight-through-stale") do |directory|
      environment = environment_in(directory)
      temporary_directory = File.join(directory, "tmp")
      stale = File.join(temporary_directory, "crystal-straight-through-1-000000000000")
      recent = File.join(temporary_directory, "crystal-straight-through-2-000000000000")
      # As a build creates them: closed to everyone but the owner, in a
      # temporary directory no one else may write to.
      File.chmod(temporary_directory, 0o700)
      {stale, recent}.each do |path|
        Dir.mkdir(path, 0o700)
        File.write(File.join(path, "left.o"), "object")
      end
      File.touch(stale, Time.utc - 25.hours)
      File.touch(recent, Time.utc - 23.hours)

      Process.capture_result(crystal, "build", "--straight-through", "-o", File.join(directory, "hello"), fixture_path("hello-world.cr"),
        env: environment).should(be_success)
      throwaway_directories_left_in(directory).should eq([File.basename(recent)])
    end
  end

  it "creates the throwaway directory readable by its owner only" do
    with_tempfile("straight-through-mode") do |directory|
      process = Process.new(crystal, ["build", "--release", "--straight-through", "-o", File.join(directory, "program"), fixture_path("multi-type.cr")],
        env: environment_in(directory), output: Process::Redirect::Close, error: Process::Redirect::Close)
      deadline = Time.instant + 60.seconds
      while throwaway_directories_left_in(directory).empty? && Time.instant < deadline
        sleep 10.milliseconds
      end
      list_of_names = throwaway_directories_left_in(directory)
      list_of_names.should_not be_empty
      File.info(File.join(directory, "tmp", list_of_names.first)).permissions.value.should eq(0o700)
      process.wait.should be_success
      throwaway_directories_left_in(directory).should be_empty
    end
  end
end

describe "`crystal spec --straight-through`" do
  it "runs the specs with --straight-through and with CRYSTAL_STRAIGHT_THROUGH=1, and leaves no cache entry for the build" do
    with_tempfile("straight-through-spec") do |directory|
      Process.capture_result(crystal, "spec", "--straight-through", fixture_path("hello-world_spec.cr"),
        env: environment_in(directory)).should(be_success)
      Process.capture_result(crystal, "spec", fixture_path("hello-world_spec.cr"),
        env: environment_in(directory, CRYSTAL_STRAIGHT_THROUGH: "1")).should(be_success)
      throwaway_directories_left_in(directory).should be_empty

      # The executable that `crystal spec` runs is written to the cache
      # directory, as with `crystal run`; no object file, bitcode file or
      # cache record is.
      Dir.glob(File.join(directory, "cache", "**", "*")).select { |path| path.ends_with?(".o") || path.ends_with?(".bc") || path.ends_with?(".hash") || path.ends_with?(".partition") }.should be_empty
    end
  end

  it "refuses a CRYSTAL_STRAIGHT_THROUGH value other than 1, 0 or empty" do
    with_tempfile("straight-through-spec-bad-value") do |directory|
      Process.capture_result(crystal, "spec", fixture_path("hello-world_spec.cr"),
        env: environment_in(directory, CRYSTAL_STRAIGHT_THROUGH: "yes"))
        .should(be_failure(1))
        .error.should(contain(%(CRYSTAL_STRAIGHT_THROUGH must be 1, 0 or empty, got "yes")))
    end
  end
end

describe "`crystal watch --straight-through`" do
  it "is refused, because the command builds the same program again on every change" do
    with_tempfile("straight-through-watch") do |directory|
      Process.capture_result(crystal, "watch", "--straight-through", fixture_path("hello-world.cr"),
        env: environment_in(directory))
        .should(be_failure(1))
        .error.should(contain("crystal watch rebuilds the same program on every change"))
    end
  end
end

describe "`crystal run --straight-through`" do
  it "runs the program, and leaves no throwaway directory and no object file in the cache" do
    with_tempfile("straight-through-run") do |directory|
      Process.capture_result(crystal, "run", "--straight-through", fixture_path("hello-world.cr"),
        env: environment_in(directory))
        .should(be_success)
        .output.should(eq("hello world\n"))
      throwaway_directories_left_in(directory).should be_empty
      Dir.glob(File.join(directory, "cache", "**", "*.o")).should be_empty
    end
  end
end

describe "`crystal eval --straight-through`" do
  it "runs the source with --straight-through and with CRYSTAL_STRAIGHT_THROUGH=1, and leaves no throwaway directory" do
    with_tempfile("straight-through-eval") do |directory|
      Process.capture_result(crystal, "eval", "--straight-through", "puts 6 * 7", env: environment_in(directory))
        .should(be_success)
        .output.should(eq("42\n"))
      Process.capture_result(crystal, "eval", "puts 6 * 7", env: environment_in(directory, CRYSTAL_STRAIGHT_THROUGH: "1"))
        .should(be_success)
        .output.should(eq("42\n"))
      throwaway_directories_left_in(directory).should be_empty
      Dir.glob(File.join(directory, "cache", "**", "*.o")).should be_empty
    end
  end

  it "refuses a CRYSTAL_STRAIGHT_THROUGH value other than 1, 0 or empty" do
    with_tempfile("straight-through-eval-bad-value") do |directory|
      Process.capture_result(crystal, "eval", "puts 6 * 7", env: environment_in(directory, CRYSTAL_STRAIGHT_THROUGH: "true"))
        .should(be_failure(1))
        .error.should(contain(%(CRYSTAL_STRAIGHT_THROUGH must be 1, 0 or empty, got "true")))
    end
  end
end
