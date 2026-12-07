require "./spec_helper"

# A release build of the multi-type fixture with *args*, its `--stats` and
# *env*, in a cache of its own under *cache_dir* named *name*, so every
# build optimizes its partitions and reports them.
private def build_release(name, output_path, cache_dir, *args, env = {} of String => String?)
  Process.capture_result(crystal, "build", "--release", "--stats", *args,
    "-o", output_path, fixture_path("multi-type.cr"),
    env: {"CRYSTAL_CACHE_DIR" => File.join(cache_dir, name)}.merge(env))
end

describe "`crystal build` thread limit" do
  it "refuses a --threads value that is not a whole number of at least 1" do
    {"0", "-3", "many", "4x"}.each do |thread_limit_text|
      Process.capture_result(crystal, "build", "--no-codegen", "--threads=#{thread_limit_text}", fixture_path("hello-world.cr"))
        .should(be_failure(1))
        .error.should(contain("invalid --threads: #{thread_limit_text.inspect} (give a whole number of threads, at least 1)"))
    end
  end

  it "refuses a CRYSTAL_BUILD_THREADS value that is not a whole number of at least 1" do
    {"0", "-3", "many"}.each do |thread_limit_text|
      Process.capture_result(crystal, "build", "--no-codegen", fixture_path("hello-world.cr"),
        env: {"CRYSTAL_BUILD_THREADS" => thread_limit_text})
        .should(be_failure(1))
        .error.should(contain("invalid CRYSTAL_BUILD_THREADS: #{thread_limit_text.inspect}"))
    end
  end

  it "takes CRYSTAL_BUILD_THREADS, lets --threads win over it, and keeps a count given with --release-units" do
    with_tempfile("build-threads-cache") do |cache_dir|
      with_temp_executable "build-threads" do |output_path|
        from_environment = build_release("environment", output_path, cache_dir, env: {"CRYSTAL_BUILD_THREADS" => "2"}).should(be_success)
        # Below 16 threads a count that follows the machine is 8.
        from_environment.output.should contain("8 partitions from this machine")
        from_environment.output.should contain("at most 2 threads (--threads, CRYSTAL_BUILD_THREADS)")

        from_option = build_release("option", output_path, cache_dir, "--threads", "3", env: {"CRYSTAL_BUILD_THREADS" => "2"}).should(be_success)
        from_option.output.should contain("at most 3 threads (--threads, CRYSTAL_BUILD_THREADS)")

        given = build_release("given", output_path, cache_dir, "--threads", "3", "--release-units", "5").should(be_success)
        given.output.should contain("5 partitions as given (--release-units); at most 3 threads")
      end
    end
  end
end
