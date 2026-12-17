require "./spec_helper"
require "../support/env"

private MULTI_TYPE_OUTPUT = <<-OUTPUT
  circle 3.14
  rectangle 7.0
  circle 0.79
  total 10.93
  {"shapes" => 3}

  OUTPUT

private HANDOFF_STATS_LINE = "object files were built and linked by a compiler process of their own"

private def build_with_four_threads(fixture_name, output_path, cache_dir, *extra_args)
  Process.capture_result(crystal, "build", "--threads", "4", "--stats", *extra_args,
    "-o", output_path, fixture_path(fixture_name),
    env: {"CRYSTAL_CACHE_DIR" => cache_dir})
end

private def list_of_cache_files(cache_dir, pattern) : Array(String)
  Dir.glob(File.join(cache_dir, "**", pattern))
end

describe "`crystal build` with the object stage handoff" do
  it "skips dsymutil by default in an optimized handoff build" do
    with_tempfile("handoff-no-dsymutil-cache") do |cache_dir|
      with_temp_executable "handoff-no-dsymutil" do |output_path|
        build = build_with_four_threads("multi-type.cr", output_path, cache_dir, "-O1", "--incremental").should(be_success)
        build.output.should contain(HANDOFF_STATS_LINE)

        list_of_stage_names = build.output.split(/[\r\n]/).compact_map { |line| line.match(/^([A-Za-z][^:\[]*): +\d\d:\d\d:\d\d\.\d+ \(/).try(&.[1]) }
        list_of_stage_names.should_not contain("dsymutil")
        File.exists?("#{output_path}.dwarf").should be_false

        Process.capture_result(output_path)
          .should(be_success)
          .output.should(eq(MULTI_TYPE_OUTPUT))
      end
    end
  end

  it "hands over modules that IR generation spilled to disk in several parts" do
    with_tempfile("handoff-spill-cache") do |cache_dir|
      with_temp_executable "handoff-spill" do |output_path|
        build = build_with_four_threads("multi-type.cr", output_path, cache_dir, "--resident-modules", "2").should(be_success)
        build.output.should contain(HANDOFF_STATS_LINE)
        build.output.should match(/modules made of several parts: [1-9]\d/)
        build.output.should contain("no previous .o files were reused")

        # Every unit has one object, built from all of its parts.
        list_of_bitcode_files = list_of_cache_files(cache_dir, "*.bc")
        list_of_part_files = list_of_bitcode_files.select(&.matches?(/\.part\d+\.bc\z/))
        list_of_part_files.size.should be > 10
        (list_of_bitcode_files - list_of_part_files).each do |bitcode_file|
          File.size(bitcode_file.rchop(".bc") + ".o").should be > 0
        end

        Process.capture_result(output_path)
          .should(be_success)
          .output.should(eq(MULTI_TYPE_OUTPUT))

        unchanged_build = build_with_four_threads("multi-type.cr", output_path, cache_dir, "--resident-modules", "2").should(be_success)
        unchanged_build.output.should contain("all previous .o files were reused")
      end
    end
  end

  it "reuses the object files of an unchanged build and rebuilds only a missing one" do
    with_tempfile("handoff-reuse-cache") do |cache_dir|
      with_temp_executable "handoff-reuse" do |output_path|
        build_with_four_threads("multi-type.cr", output_path, cache_dir).should(be_success)
        list_of_object_files = list_of_cache_files(cache_dir, "*.o")
        list_of_object_files.size.should be > 4

        unchanged_build = build_with_four_threads("multi-type.cr", output_path, cache_dir).should(be_success)
        unchanged_build.output.should contain("all previous .o files were reused")
        unchanged_build.output.should_not contain("worker processes")
        unchanged_build.output.should_not contain(HANDOFF_STATS_LINE)

        circle_object_file = list_of_object_files.find!(&.includes?("C-ircle"))
        File.delete(circle_object_file)

        partial_build = build_with_four_threads("multi-type.cr", output_path, cache_dir).should(be_success)
        partial_build.output.should contain("#{list_of_object_files.size - 1}/#{list_of_object_files.size} .o files were reused")
        partial_build.output.should match(/These modules were not reused:\n - Circle \(C-ircle\S*\.bc\)\n/)
        partial_build.output.should contain("object files were built by 1 worker processes")
        partial_build.output.should contain(HANDOFF_STATS_LINE)
        File.size(circle_object_file).should be > 0

        Process.capture_result(output_path)
          .should(be_success)
          .output.should(eq(MULTI_TYPE_OUTPUT))
      end
    end
  end

  it "hands the bitcode hashes over: each object gets its record, and the next build decides by hash" do
    with_tempfile("handoff-hash-cache", "handoff-hash-program") do |cache_dir, program_dir|
      with_temp_executable "handoff-hash" do |output_path|
        Dir.mkdir_p(program_dir)
        program_path = File.join(program_dir, "program.cr")
        build_program = ->(list_of_extra_args : Array(String)) do
          list_of_arguments = [crystal, "build", "--threads", "4", "--stats"] + list_of_extra_args + ["-o", output_path, program_path]
          Process.capture_result(list_of_arguments, env: {"CRYSTAL_CACHE_DIR" => cache_dir})
        end
        source = "class Greeter\n  def greeting(count)\n    count > 0 ? \"hello again\" : \"hello 1\"\n  end\nend\n" \
                 "class Counter\n  def initialize(@count : Int32)\n  end\n\n  def count\n    @count\n  end\nend\n" \
                 "puts Greeter.new.greeting(Counter.new(ARGV.size).count)\n"

        File.write(program_path, source)
        first_build = build_program.call(["--resident-modules", "2"]).should(be_success)
        first_build.output.should contain(HANDOFF_STATS_LINE)
        list_of_object_files = list_of_cache_files(cache_dir, "*.o")
        list_of_object_files.size.should be > 4
        list_of_cache_files(cache_dir, "*.hash").size.should eq(list_of_object_files.size)
        Process.capture_result(output_path).should(be_success).output.should eq("hello 1\n")

        # The cached bitcode is not read again: without it, every object is
        # still known to be up to date.
        list_of_cache_files(cache_dir, "*.bc").each { |bitcode_file| File.delete(bitcode_file) }
        unchanged_build = build_program.call(["--resident-modules", "2"]).should(be_success)
        unchanged_build.output.should contain("all previous .o files were reused")
        unchanged_build.output.should contain("object reuse was decided by bitcode hash for #{list_of_object_files.size} modules, by comparing bitcode files for 0")

        # One character changes: the bitcode keeps its size, its hash changes.
        File.write(program_path, source.sub("hello 1", "hello 2"))
        edited_build = build_program.call(["--resident-modules", "2"]).should(be_success)
        edited_build.output.should contain(HANDOFF_STATS_LINE)
        edited_build.output.should contain("#{list_of_object_files.size - 1}/#{list_of_object_files.size} .o files were reused")
        edited_build.output.should match(/These modules were not reused:\n - Greeter \(G-reeter\S*\.bc\)\n/)
        list_of_cache_files(cache_dir, "*.hash").size.should eq(list_of_object_files.size)
        list_of_cache_files(cache_dir, "*.new.bc").should be_empty
        Process.capture_result(output_path).should(be_success).output.should eq("hello 2\n")
      end
    end
  end

  it "reports the warnings of the build after the handoff, and fails on them when asked to" do
    with_tempfile("handoff-warning-cache") do |cache_dir|
      with_temp_executable "handoff-warning" do |output_path|
        build = build_with_four_threads("deprecated-call.cr", output_path, cache_dir).should(be_success)
        build.output.should contain(HANDOFF_STATS_LINE)
        build.error.should contain("Deprecated ::old_greeting")
        build.error.should contain("A total of 1 warnings were found.")

        File.delete(output_path)
        strict_build = build_with_four_threads("deprecated-call.cr", output_path, cache_dir,
          "--error-on-warnings", "--no-cache").should(be_failure)
        strict_build.output.should contain(HANDOFF_STATS_LINE)
        strict_build.error.should contain("A total of 1 warnings were found.")
        Process.capture_result(output_path).should(be_success).output.should eq("hello\n")
      end
    end
  end

  it "builds in the compiler process itself with --no-object-stage-handoff" do
    with_tempfile("handoff-off-cache") do |cache_dir|
      with_temp_executable "handoff-off" do |output_path|
        build = build_with_four_threads("multi-type.cr", output_path, cache_dir,
          "--no-object-stage-handoff", "--object-memory-budget", "1").should(be_success)
        build.output.should_not contain(HANDOFF_STATS_LINE)

        # A budget below any module's estimate lets one module run at a time.
        build.output.should contain("object files were built by 1 worker processes")
        build.output.should contain("(budget 1 MB)")

        Process.capture_result(output_path)
          .should(be_success)
          .output.should(eq(MULTI_TYPE_OUTPUT))
      end
    end
  end

  it "hands over an incremental build, whose cache takes effect once the executable is linked" do
    with_tempfile("handoff-incremental-cache", "handoff-incremental-program") do |cache_dir, program_dir|
      with_temp_executable "handoff-incremental" do |output_path|
        Dir.mkdir_p(program_dir)
        program_path = File.join(program_dir, "program.cr")
        build_program = ->(list_of_extra_args : Array(String)) do
          list_of_arguments = [crystal, "build", "--incremental", "--threads", "4", "--stats"] + list_of_extra_args + ["-o", output_path, program_path]
          Process.capture_result(list_of_arguments, env: {"CRYSTAL_CACHE_DIR" => cache_dir})
        end

        File.write(program_path, "class Greeter\n  def greeting(count)\n    count > 0 ? \"hello again\" : \"hello\"\n  end\nend\nputs Greeter.new.greeting(ARGV.size)\n")
        first_build = build_program.call([] of String).should(be_success)
        first_build.output.should contain(HANDOFF_STATS_LINE)
        first_build.output.should contain("Parse cache:")
        list_of_cache_files(cache_dir, "incremental_cache.json").size.should eq(1)
        list_of_cache_files(cache_dir, "incremental_cache.pending.json").should be_empty
        Process.capture_result(output_path).should(be_success).output.should eq("hello\n")

        unchanged_build = build_program.call([] of String).should(be_success)
        unchanged_build.output.should contain("No source changes detected")

        # The edited program fails to link: the cache of the first build
        # stays, so the next build compiles the edit instead of keeping the
        # executable of the first build.
        File.write(program_path, "class Greeter\n  def greeting(count)\n    count > 0 ? \"goodbye again\" : \"goodbye\"\n  end\nend\nputs Greeter.new.greeting(ARGV.size)\n")
        File.touch(program_path, Time.utc + 5.seconds)
        build_program.call(["--link-flags=-lobject_stage_handoff_spec_missing_library"]).should(be_failure)

        edited_build = build_program.call([] of String).should(be_success)
        edited_build.output.should_not contain("No source changes detected")
        Process.capture_result(output_path).should(be_success).output.should eq("goodbye\n")
      end
    end
  end
end

describe "Crystal::Command" do
  describe "#run" do
    it "documents the compiler ceiling and the disabled value" do
      help = Process.capture_result(crystal, "build", "--help").should(be_success)
      help.output.should contain("--memory-ceiling SIZE")
      help.output.should contain("ceiling less 256 MiB")
      help.output.should contain("none to disable")
      help.output.should contain("min(4000000000 bytes, 3/4 RAM)")
    end

    context "at the boundary" do
      it "shares a lowered ceiling with workers and respects legacy budgets in either order" do
        with_tempfile("ceiling-cache") do |cache_dir|
          with_temp_executable "ceiling" do |output_path|
            with_env("CRYSTAL_MEMORY_BUDGET": "512M") do
              build_with_four_threads("multi-type.cr", output_path, cache_dir, "--memory-ceiling", "8G")
                .should(be_success).output.should contain("budget 256 MB")
              build_with_four_threads("multi-type.cr", output_path, cache_dir, "--memory-budget", "1G", "--memory-ceiling", "256M", "--no-cache")
                .should(be_success).output.should contain("budget 128 MB")
              build_with_four_threads("multi-type.cr", output_path, cache_dir, "--memory-ceiling", "none", "--memory-budget", "1G", "--no-cache")
                .should(be_success).output.should contain("budget 768 MB")
            end
            Process.capture_result(output_path).should(be_success).output.should eq(MULTI_TYPE_OUTPUT)
          end
        end
      end
    end

    context "just past the boundary" do
      it "requires a valid size or none for --memory-ceiling" do
        missing = Process.capture_result(crystal, "build", "--memory-ceiling").should(be_failure)
        missing.status.success?.should be_false
        missing.error.should contain("Missing option: --memory-ceiling")
        invalid = Process.capture_result(crystal, "build", "--memory-ceiling", "262143K").should(be_failure)
        invalid.error.should contain("Invalid --memory-ceiling")
      end
    end
  end
end

describe "Crystal::Compiler::ObjectStage" do
  describe "#perform" do
    it "builds, links and reports from the process that takes over, and the program runs" do
      with_tempfile("handoff-cache") do |cache_dir|
        with_temp_executable "handoff" do |output_path|
          build = build_with_four_threads("multi-type.cr", output_path, cache_dir, "-O3", "--dsymutil", "--progress").should(be_success)

          build.output.should contain(HANDOFF_STATS_LINE)
          build.output.should contain("object files were built by 4 worker processes")
          build.output.should contain("no previous .o files were reused")
          build.output.should match(/modules in flight at most: \d+\.\d MB of bitcode, estimated \d+ MB of worker memory \(budget \d+ MB\)/)

          # Every stage is timed once, in the order of a build without handoff.
          list_of_stage_names = build.output.split(/[\r\n]/).compact_map { |line| line.match(/^([A-Za-z][^:\[]*): +\d\d:\d\d:\d\d\.\d+ \(/).try(&.[1]) }
          list_of_stage_names.count("Codegen (crystal)").should eq(1)
          list_of_stage_names.count("Codegen (bc+obj)").should eq(1)
          list_of_stage_names.count("Codegen (linking)").should eq(1)
          {% if flag?(:darwin) %}
            list_of_stage_names.last(4).should eq(["Codegen (crystal)", "Codegen (bc+obj)", "Codegen (linking)", "dsymutil"])
          {% else %}
            # dsymutil, which writes the debug companion, is a stage on macOS only.
            list_of_stage_names.last(3).should eq(["Codegen (crystal)", "Codegen (bc+obj)", "Codegen (linking)"])
            list_of_stage_names.should_not contain("dsymutil")
          {% end %}
          build.output.should match(/\[\d+\/17\] \[\d+\/\d+\] Codegen \(bc\+obj\)/)

          list_of_cache_files(cache_dir, "object-stage-handoff.json").should be_empty
          {% if flag?(:darwin) %}
            File.exists?("#{output_path}.dwarf").should be_true
          {% end %}

          Process.capture_result(output_path)
            .should(be_success)
            .output.should(eq(MULTI_TYPE_OUTPUT))
        end
      end
    end

    context "at the boundary of the minimum CLI budget" do
      {% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
        it "hands over a partitioned release build under a tight memory budget, cleans scratch bitcode, and reuses partitions" do
          with_tempfile("handoff-release-partitions-cache") do |cache_dir|
            with_temp_executable "handoff-release-partitions" do |output_path|
              first_build = Process.capture_result(
                crystal, "build", "--release", "--release-units", "2", "--memory-budget", "256M", "--stats",
                "-o", output_path, fixture_path("multi-type.cr"),
                env: {"CRYSTAL_CACHE_DIR" => cache_dir}
              ).should(be_success)

              first_build.output.should contain(HANDOFF_STATS_LINE)
              first_build.output.should contain("resumed split release partitions after raw handoff (build lock inherited)")
              first_build.output.should contain("2 partitions as given (--release-units)")
              first_build.output.should contain("0/2 release partitions of _main kept their .o files")
              list_of_cache_files(cache_dir, "*.handoff.bc").should be_empty
              list_of_cache_files(cache_dir, "*.input.bc").should be_empty
              list_of_cache_files(cache_dir, "*.spill.bc").should be_empty
              list_of_cache_files(cache_dir, "object-stage-handoff.json").should be_empty
              Process.capture_result(output_path).should(be_success).output.should eq(MULTI_TYPE_OUTPUT)

              second_build = Process.capture_result(
                crystal, "build", "--release", "--release-units", "2", "--memory-budget", "256M", "--stats",
                "-o", output_path, fixture_path("multi-type.cr"),
                env: {"CRYSTAL_CACHE_DIR" => cache_dir}
              ).should(be_success)

              second_build.output.should contain("2/2 release partitions of _main kept their .o files")
              Process.capture_result(output_path).should(be_success).output.should eq(MULTI_TYPE_OUTPUT)
            end
          end
        end
      {% end %}
    end

    {% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
      it "preserves the linked output and its debug companion when a comment edit reuses every partition" do
        with_tempfile("split-reuse-cache", "split-reuse-source") do |cache_dir, program_dir|
          with_temp_executable "split-reuse" do |output_path|
            Dir.mkdir_p(program_dir)
            program_path = File.join(program_dir, "program.cr")
            text = File.read(fixture_path("multi-type.cr"))
            File.write(program_path, text)
            args = [crystal, "build", "--release", "--incremental", "--release-units", "2", "--memory-budget", "256M",
                    "--dsymutil", "--stats", "-o", output_path, program_path]
            first = Process.capture_result(args, env: {"CRYSTAL_CACHE_DIR" => cache_dir}).should(be_success)
            first.output.should contain("0/2 release partitions")
            first.output.should_not contain("Linking skipped")
            original_time = File.info(output_path).modification_time
            {% if flag?(:darwin) %}
              dwarf_time = File.info("#{output_path}.dwarf").modification_time
            {% end %}
            File.write(program_path, "#{text}\n# comment only\n")
            File.touch(program_path, Time.utc + 5.seconds)
            second = Process.capture_result(args, env: {"CRYSTAL_CACHE_DIR" => cache_dir}).should(be_success)
            second.output.should contain("2/2 release partitions")
            second.output.should contain("Linking skipped (all .o files reused, binary unchanged)")
            second.output.should contain("resumed split release partitions after raw handoff")
            File.info(output_path).modification_time.should eq(original_time)
            {% if flag?(:darwin) %}
              File.info("#{output_path}.dwarf").modification_time.should eq(dwarf_time)
            {% end %}
            Process.capture_result(output_path).should(be_success).output.should eq(MULTI_TYPE_OUTPUT)
          end
        end
      end
    {% end %}

    context "just past the boundary of a linkable build" do
      it "exits with the status and the message of a build without handoff when the link fails" do
        with_tempfile("handoff-link-failure-cache", "handoff-link-failure-cache-in-process") do |cache_dir, in_process_cache_dir|
          with_temp_executable "handoff-link-failure" do |output_path|
            missing_library = "--link-flags=-lobject_stage_handoff_spec_missing_library"

            handed_off_build = build_with_four_threads("multi-type.cr", output_path, cache_dir, missing_library)
            in_process_build = build_with_four_threads("multi-type.cr", output_path, in_process_cache_dir,
              missing_library, "--no-object-stage-handoff")

            handed_off_build.status.success?.should be_false
            handed_off_build.status.should eq(in_process_build.status)
            handed_off_build.error.should contain("Error: execution of command failed with exit status")
            handed_off_build.error.should contain("object_stage_handoff_spec_missing_library")
            handed_off_build.output.should_not contain(HANDOFF_STATS_LINE)
            handed_off_build.output.should contain("Codegen (bc+obj):")
            in_process_build.error.should contain("Error: execution of command failed with exit status")
            File.exists?(output_path).should be_false
          end
        end
      end
    end
  end
end
