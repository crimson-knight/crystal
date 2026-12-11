require "./spec_helper"

private def list_of_stats_stage_names(output : String) : Array(String)
  output.split(/[\r\n]/).compact_map do |line|
    line.match(/^([A-Za-z][^:\[]*): +\d\d:\d\d:\d\d\.\d+ \(/).try(&.[1])
  end
end

describe "`crystal build` dsymutil behavior" do
  it "skips dsymutil by default in a release build" do
    with_tempfile("dsymutil-release-default-cache", "dsymutil-release-default", "dsymutil-release-default.dwarf") do |cache_dir, output_path, dwarf_path|
      build = Process.capture_result(crystal, "build", "--release", "--prelude=empty", "--stats",
        "-o", output_path, fixture_path("empty-hello-world.cr"),
        env: {"CRYSTAL_CACHE_DIR" => cache_dir}).should(be_success)

      list_of_stats_stage_names(build.output).should_not contain("dsymutil")
      File.exists?(dwarf_path).should be_false

      Process.capture_result(output_path)
        .should(be_success)
        .output.should(eq("hello world\n"))
    end
  end

  it "runs dsymutil in a release build when --dsymutil is passed on macOS" do
    with_tempfile("dsymutil-release-optin-cache", "dsymutil-release-optin", "dsymutil-release-optin.dwarf") do |cache_dir, output_path, dwarf_path|
      build = Process.capture_result(crystal, "build", "--release", "--dsymutil", "--prelude=empty", "--stats",
        "-o", output_path, fixture_path("empty-hello-world.cr"),
        env: {"CRYSTAL_CACHE_DIR" => cache_dir}).should(be_success)

      list_of_stage_names = list_of_stats_stage_names(build.output)
      {% if flag?(:darwin) %}
        list_of_stage_names.should contain("dsymutil")
        File.exists?(dwarf_path).should be_true
      {% else %}
        list_of_stage_names.should_not contain("dsymutil")
        File.exists?(dwarf_path).should be_false
      {% end %}

      Process.capture_result(output_path)
        .should(be_success)
        .output.should(eq("hello world\n"))
    end
  end

  it "keeps debug build and crystal run behavior unchanged" do
    with_tempfile("dsymutil-debug-cache", "dsymutil-debug", "dsymutil-debug.dwarf") do |cache_dir, output_path, dwarf_path|
      build = Process.capture_result(crystal, "build", "--debug", "--prelude=empty", "--stats",
        "-o", output_path, fixture_path("empty-hello-world.cr"),
        env: {"CRYSTAL_CACHE_DIR" => cache_dir}).should(be_success)

      list_of_stats_stage_names(build.output).should_not contain("dsymutil")
      File.exists?(dwarf_path).should be_false

      run_default = Process.capture_result(crystal, "run", "--prelude=empty", "--stats",
        fixture_path("empty-hello-world.cr"),
        env: {"CRYSTAL_CACHE_DIR" => cache_dir}).should(be_success)
      {% if flag?(:darwin) %}
        list_of_stats_stage_names(run_default.output).should contain("dsymutil")
      {% else %}
        list_of_stats_stage_names(run_default.output).should_not contain("dsymutil")
      {% end %}

      run_without_dsymutil = Process.capture_result(crystal, "run", "--no-dsymutil", "--prelude=empty", "--stats",
        fixture_path("empty-hello-world.cr"),
        env: {"CRYSTAL_CACHE_DIR" => cache_dir}).should(be_success)
      list_of_stats_stage_names(run_without_dsymutil.output).should_not contain("dsymutil")
    end
  end

  it "accepts --dsymutil for a non-macOS target without running dsymutil" do
    with_tempfile("dsymutil-non-macos-cache") do |cache_dir|
      with_tempdir("dsymutil-non-macos-out") do
        build = Process.capture_result(crystal, "build", "--release", "--dsymutil", "--cross-compile",
          "--target", "x86_64-unknown-linux-gnu", "--prelude=empty", "--stats",
          "-o", "linux-hello", fixture_path("empty-hello-world.cr"),
          env: {"CRYSTAL_CACHE_DIR" => cache_dir}).should(be_success)

        list_of_stats_stage_names(build.output).should_not contain("dsymutil")
        File.exists?("linux-hello.dwarf").should be_false
      end
    end
  end
end
