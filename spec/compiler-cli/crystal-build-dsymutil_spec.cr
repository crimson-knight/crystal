require "./spec_helper"

private def list_of_stats_stage_names(output : String) : Array(String)
  output.split(/[\r\n]/).compact_map do |line|
    if match = line.match(/^([A-Za-z][^:\[]*): +\d\d:\d\d:\d\d\.\d+ \(/)
      match[1]
    end
  end
end

# The debug map entries (`N_OSO` stabs) of *executable*: one per object
# file whose DWARF `dsymutil` could read. Empty when the objects were built
# without DWARF.
private def list_of_debug_map_objects(executable : String) : Array(String)
  Process.capture_result("nm", "-ap", executable).should(be_success)
    .output.lines.select(&.includes?(" OSO "))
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

  it "preserves the source debug flag in --straight-through builds, and honors explicit --debug, --no-debug and --dsymutil" do
    with_tempfile("dsymutil-straight-through-debug") do |directory|
      Dir.mkdir_p(directory)
      source_path = File.join(directory, "debug_flag.cr")
      File.write(source_path, <<-CRYSTAL)
        lib LibC
          fun puts(str : UInt8*) : Int32
          fun exit(code : Int32) : NoReturn
        end

        s = {% if flag?(:debug) %}"debug=true"{% else %}"debug=false"{% end %}
        LibC.puts(pointerof(s.@c))
        LibC.exit(0)
        CRYSTAL

      cache_dir = File.join(directory, "cache")
      tmp_dir = File.join(directory, "tmp")
      Dir.mkdir_p(tmp_dir)
      env = {"CRYSTAL_CACHE_DIR" => cache_dir, "TMPDIR" => tmp_dir}

      # 1. Default release keeps DWARF debug info and skips dsymutil.
      default_bin = File.join(directory, "default_release")
      default_build = Process.capture_result(crystal, "build", "--release", "--prelude=empty", "--stats",
        "-o", default_bin, source_path, env: env).should(be_success)
      list_of_stats_stage_names(default_build.output).should_not contain("dsymutil")
      File.exists?("#{default_bin}.dwarf").should be_false
      Process.capture_result(default_bin).should(be_success).output.strip.should(eq("debug=true"))
      {% if flag?(:darwin) %}
        list_of_debug_map_objects(default_bin).should_not be_empty
      {% end %}

      # 2. --straight-through without --dsymutil compiles the same source as
      #    the default release build (it writes no DWARF on macOS, which only
      #    changes the objects, never what `flag?(:debug)` selects).
      st_bin = File.join(directory, "straight_through")
      st_build = Process.capture_result(crystal, "build", "--release", "--straight-through", "--prelude=empty", "--stats",
        "-o", st_bin, source_path, env: env).should(be_success)
      list_of_stats_stage_names(st_build.output).should_not contain("dsymutil")
      File.exists?("#{st_bin}.dwarf").should be_false
      Process.capture_result(st_bin).should(be_success).output.strip.should(eq("debug=true"))
      {% if flag?(:darwin) %}
        list_of_debug_map_objects(st_bin).should be_empty
      {% end %}

      # 3. --straight-through with --dsymutil keeps DWARF and runs dsymutil on macOS.
      st_dsym_bin = File.join(directory, "straight_through_dsym")
      st_dsym_build = Process.capture_result(crystal, "build", "--release", "--straight-through", "--dsymutil", "--prelude=empty", "--stats",
        "-o", st_dsym_bin, source_path, env: env).should(be_success)
      Process.capture_result(st_dsym_bin).should(be_success).output.strip.should(eq("debug=true"))
      {% if flag?(:darwin) %}
        list_of_stats_stage_names(st_dsym_build.output).should contain("dsymutil")
        File.exists?("#{st_dsym_bin}.dwarf").should be_true
      {% else %}
        list_of_stats_stage_names(st_dsym_build.output).should_not contain("dsymutil")
        File.exists?("#{st_dsym_bin}.dwarf").should be_false
      {% end %}

      # 4. --straight-through with explicit --debug keeps DWARF without running dsymutil.
      st_debug_bin = File.join(directory, "straight_through_debug")
      st_debug_build = Process.capture_result(crystal, "build", "--release", "--straight-through", "--debug", "--prelude=empty", "--stats",
        "-o", st_debug_bin, source_path, env: env).should(be_success)
      list_of_stats_stage_names(st_debug_build.output).should_not contain("dsymutil")
      File.exists?("#{st_debug_bin}.dwarf").should be_false
      Process.capture_result(st_debug_bin).should(be_success).output.strip.should(eq("debug=true"))
      {% if flag?(:darwin) %}
        list_of_debug_map_objects(st_debug_bin).should_not be_empty
      {% end %}

      # 5. --straight-through with --no-debug --dsymutil drops DWARF and skips dsymutil.
      st_nodebug_dsym_bin = File.join(directory, "straight_through_nodebug_dsym")
      st_nodebug_dsym_build = Process.capture_result(crystal, "build", "--release", "--straight-through", "--no-debug", "--dsymutil", "--prelude=empty", "--stats",
        "-o", st_nodebug_dsym_bin, source_path, env: env).should(be_success)
      list_of_stats_stage_names(st_nodebug_dsym_build.output).should_not contain("dsymutil")
      File.exists?("#{st_nodebug_dsym_bin}.dwarf").should be_false
      Process.capture_result(st_nodebug_dsym_bin).should(be_success).output.strip.should(eq("debug=false"))
      {% if flag?(:darwin) %}
        list_of_debug_map_objects(st_nodebug_dsym_bin).should be_empty
      {% end %}
    end
  end
end
