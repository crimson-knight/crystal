require "../../spec_helper"
require "../../support/env"

# Release builds are split on macOS and Linux hosts only.
{% skip_file unless flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}

private PARTITION_RECORDS_PROGRAM = <<-CRYSTAL
  class Counter
    @@count = 0

    @[NoInline]
    def self.bump
      @@count += 1
    end

    def self.count
      @@count
    end
  end

  LOOKUP = {"alpha" => 1, "beta" => 2}

  def risky(number)
    raise ArgumentError.new("bad \#{number}") if number.odd?
    number * 2
  end

  5.times { Counter.bump }
  puts Counter.count, LOOKUP["beta"]
  puts (1..4).map { |number| risky(number) rescue "rescued" }.inspect
  CRYSTAL

private PARTITION_RECORDS_OUTPUT = "5\n2\n[\"rescued\", 4, \"rescued\", 8]\n"

# The edits of the edit matrix: each one changes *source* in another way.
private LIST_OF_EDITS = {
  "a body"          => ->(source : String) { source.sub("@@count += 1", "@@count += 1\n    @@count += 0") },
  "an added method" => ->(source : String) { source.sub("  def self.count\n", "  def self.added : Int32\n    @@count * 3\n  end\n\n  def self.count\n").sub("puts Counter.count,", "puts Counter.count, Counter.added,") },
  "a signature"     => ->(source : String) { source.sub("def risky(number)", "def risky(number, factor = 3)").sub("number * 2", "number * factor") },
}

# Builds `directory/program.cr` from *source* with `--release` in four
# partitions and no debug information, writing the whole-module bitcode when
# *module_bitcode* says so, incrementally when *incremental* says so, and
# returns the compiler. Every executable is
# written as `<label>/program`: the linker signs an executable with its file
# name, and executables compared byte for byte must not differ there.
private def build_partitioned_program(directory, label, source = PARTITION_RECORDS_PROGRAM, *, module_bitcode = false, incremental = false,
                                      configure : (Crystal::Compiler -> Nil)? = nil) : Crystal::Compiler
  program = File.join(directory, "program.cr")
  File.write(program, source)
  Dir.mkdir_p(File.join(directory, label))

  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.release_units = 4
  compiler.release_islands = false
  compiler.n_threads = 8
  compiler.debug = Crystal::Debug::None
  compiler.release_module_bitcode = module_bitcode
  compiler.incremental = incremental
  configure.try &.call(compiler)
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, source), executable_of(directory, label))
  compiler
end

private def executable_of(directory, label) : String
  File.join(directory, label, "program")
end

private def program_cache_directory(directory) : String
  Crystal::CacheDir.instance.directory_for(File.join(directory, "program.cr"))
end

# The bytes of the four partition objects of the last build.
private def partition_objects(directory) : Array(String)
  Array.new(4) { |index| File.read(File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")) }
end

private def partition_object_modification_times(directory) : Array(Time)
  Array.new(4) { |index| File.info(File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")).modification_time }
end

private def whole_module_cache_files(directory) : Array(String)
  {"_main.o3.bc", "_main.o3.hash"}.select { |name| File.exists?(File.join(program_cache_directory(directory), name)) }.to_a
end

private def cache_files_ending_with(directory, extension) : Array(String)
  Dir.children(program_cache_directory(directory)).select(&.ends_with?(extension))
end

private def partition_record_count(directory) : Int32
  Dir.children(program_cache_directory(directory)).count(&.ends_with?(Crystal::PartitionObjectRecord::FILE_EXTENSION))
end

private def unit_with_partitions(compiler) : Crystal::Compiler::ObjectStage::UnitSummary
  compiler.last_list_of_unit_summaries.find! { |unit| unit.original_name == "_main" }
end

describe "Compiler#release_module_bitcode?" do
  it "is on for CRYSTAL_RELEASE_MODULE_BC=1 only, and leaves the build identity as it is" do
    with_env("CRYSTAL_RELEASE_MODULE_BC": nil) { Crystal::Compiler.new.release_module_bitcode?.should be_false }
    {"", "0", "true", "yes", " 1"}.each do |value|
      with_env("CRYSTAL_RELEASE_MODULE_BC": value) { Crystal::Compiler.new.release_module_bitcode?.should be_false }
    end
    with_env("CRYSTAL_RELEASE_MODULE_BC": "1") { Crystal::Compiler.new.release_module_bitcode?.should be_true }

    identity = with_env("CRYSTAL_RELEASE_MODULE_BC": nil) { Crystal::Compiler.new.build_shape_identity }
    with_env("CRYSTAL_RELEASE_MODULE_BC": "1") { Crystal::Compiler.new.build_shape_identity.should eq(identity) }
  end

  it "keeps only partition records at two release units, the fewest that split, and keeps both on an unchanged rebuild" do
    with_tempfile("release_partition_records_two_units") do |directory|
      Dir.mkdir_p(directory)
      two_units = ->(compiler : Crystal::Compiler) { compiler.release_units = 2; nil }
      FileUtils.rm_rf(program_cache_directory(directory))
      first = build_partitioned_program(directory, "first", configure: two_units)
      whole_module_cache_files(directory).should be_empty
      partition_record_count(directory).should eq(2)
      unit_with_partitions(first).reused_partition_count.should eq(0)

      unchanged = build_partitioned_program(directory, "unchanged", configure: two_units)
      unit_with_partitions(unchanged).reused_partition_count.should eq(2)
      whole_module_cache_files(directory).should be_empty
      Process.capture(executable_of(directory, "unchanged")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end

  it "keeps the whole-module cache of a release unit that is not split into partitions, which keeps an unchanged unit" do
    {
      "one release unit"        => ->(compiler : Crystal::Compiler) { compiler.release_units = 1; nil },
      "--no-release-partitions" => ->(compiler : Crystal::Compiler) { compiler.release_partitions = false; nil },
    }.each do |shape_name, configure|
      with_tempfile("release_partition_records_whole_#{shape_name.gsub(/\W+/, "_")}") do |directory|
        Dir.mkdir_p(directory)
        FileUtils.rm_rf(program_cache_directory(directory))
        first = build_partitioned_program(directory, "first", configure: configure)
        cache_files_ending_with(directory, ".bc").should_not be_empty
        cache_files_ending_with(directory, ".hash").should_not be_empty
        first.last_list_of_unit_summaries.find! { |unit| unit.original_name == "_main" }.reused_previous_compilation?.should be_false

        unchanged = build_partitioned_program(directory, "unchanged", configure: configure)
        unchanged.last_list_of_unit_summaries.find! { |unit| unit.original_name == "_main" }.reused_previous_compilation?.should be_true
        Process.capture(executable_of(directory, "unchanged")).should eq(PARTITION_RECORDS_OUTPUT)
      end
    end
  end

  it "skips the link of an --incremental build whose edit kept every partition" do
    with_tempfile("release_partition_records_incremental_link") do |directory|
      Dir.mkdir_p(directory)
      # A comment reworded on its own line moves no line and changes no code.
      source = PARTITION_RECORDS_PROGRAM.sub("LOOKUP = ", "# The lookup table.\nLOOKUP = ")
      reworded_source = source.sub("# The lookup table.", "# The table the program looks names up in.")
      reworded_source.should_not eq(source)

      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "incremental", source, incremental: true)
      # The first build that reaches code generation after a clean
      # --incremental build renumbers what the clean build numbered fresh and
      # rebuilds most partitions; the build after it is the steady state.
      settling_source = source.sub("# The lookup table.", "# The table of lookups.")
      build_partitioned_program(directory, "incremental", settling_source, incremental: true)
      executable_info = File.info(executable_of(directory, "incremental"))
      object_times = partition_object_modification_times(directory)

      reworded = build_partitioned_program(directory, "incremental", reworded_source, incremental: true)
      reworded.compilation_skipped?.should be_false
      unit_with_partitions(reworded).reused_partition_count.should eq(4)
      reworded.link_skipped?.should be_true
      whole_module_cache_files(directory).should be_empty
      partition_object_modification_times(directory).should eq(object_times)
      File.info(executable_of(directory, "incremental")).modification_time.should eq(executable_info.modification_time)
      Process.capture(executable_of(directory, "incremental")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end

  it "keeps only the partition records of a partitioned release unit, and every partition of an unchanged program" do
    with_tempfile("release_partition_records_only") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      first = build_partitioned_program(directory, "first")
      whole_module_cache_files(directory).should be_empty
      partition_record_count(directory).should eq(4)
      unit_with_partitions(first).reused_partition_count.should eq(0)
      first_times = partition_object_modification_times(directory)

      second = build_partitioned_program(directory, "second")
      unit_with_partitions(second).reused_partition_count.should eq(4)
      partition_object_modification_times(directory).should eq(first_times)
      File.read(executable_of(directory, "second")).should eq(File.read(executable_of(directory, "first")))
      Process.capture(executable_of(directory, "second")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end

  it "builds the objects of the whole-module cache, which keeps the unit of an unchanged program" do
    with_tempfile("release_partition_records_module_bitcode") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "records")
      records_objects = partition_objects(directory)

      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "module", module_bitcode: true)
      whole_module_cache_files(directory).should eq(["_main.o3.bc", "_main.o3.hash"])
      partition_objects(directory).should eq(records_objects)
      File.read(executable_of(directory, "module")).should eq(File.read(executable_of(directory, "records")))

      unchanged = build_partitioned_program(directory, "module_again", module_bitcode: true)
      unit_with_partitions(unchanged).reused_previous_compilation?.should be_true

      # A build without the whole-module cache after one with it deletes it,
      # and keeps every partition.
      records_again = build_partitioned_program(directory, "records_again")
      whole_module_cache_files(directory).should be_empty
      unit_with_partitions(records_again).reused_partition_count.should eq(4)
      partition_objects(directory).should eq(records_objects)
    end
  end

  it "keeps only partition records in an --incremental build too, and after a comment edit rebuilds the changed partitions into the objects of a clean build" do
    with_tempfile("release_partition_records_incremental") do |directory|
      Dir.mkdir_p(directory)
      # A comment at the end of a line still changes the bitcode of the
      # module, so the unit is compiled again.
      commented_source = PARTITION_RECORDS_PROGRAM.sub("5.times { Counter.bump }", "5.times { Counter.bump } # bumped five times")
      commented_source.should_not eq(PARTITION_RECORDS_PROGRAM)

      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "clean", commented_source, incremental: true)
      clean_objects = partition_objects(directory)

      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "incremental", incremental: true)
      whole_module_cache_files(directory).should be_empty
      partition_record_count(directory).should eq(4)

      commented = build_partitioned_program(directory, "incremental", commented_source, incremental: true)
      commented.compilation_skipped?.should be_false
      whole_module_cache_files(directory).should be_empty
      reused_partition_count = unit_with_partitions(commented).reused_partition_count
      reused_partition_count.should be > 0
      reused_partition_count.should be < 4
      # A rebuilt partition is a new object, so the program is linked again.
      commented.link_skipped?.should be_false
      {% if flag?(:darwin) %}
        partition_objects(directory).should eq(clean_objects)
        File.read(executable_of(directory, "incremental")).should eq(File.read(executable_of(directory, "clean")))
      {% end %}
      # On Linux one rebuilt partition object differs from the clean build's
      # in a few bytes, with or without CRYSTAL_RELEASE_MODULE_BC=1 (older
      # behavior of --incremental, crimson-knight/crystal#411); there the
      # program must print what the clean build prints.
      Process.capture(executable_of(directory, "incremental")).should eq(Process.capture(executable_of(directory, "clean")))
      Process.capture(executable_of(directory, "incremental")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end

  LIST_OF_EDITS.each do |edit_name, edit|
    it "builds the objects of a clean build after an edit of #{edit_name}" do
      with_tempfile("release_partition_records_edit_#{edit_name.gsub(/\W+/, "_")}") do |directory|
        Dir.mkdir_p(directory)
        edited_source = edit.call(PARTITION_RECORDS_PROGRAM)
        edited_source.should_not eq(PARTITION_RECORDS_PROGRAM)

        FileUtils.rm_rf(program_cache_directory(directory))
        build_partitioned_program(directory, "clean", edited_source)
        clean_objects = partition_objects(directory)
        clean_output = Process.capture(executable_of(directory, "clean"))

        FileUtils.rm_rf(program_cache_directory(directory))
        build_partitioned_program(directory, "before")
        edited = build_partitioned_program(directory, "edited", edited_source)
        unit_with_partitions(edited).reused_partition_count.should be < 4
        partition_objects(directory).should eq(clean_objects)
        File.read(executable_of(directory, "edited")).should eq(File.read(executable_of(directory, "clean")))
        Process.capture(executable_of(directory, "edited")).should eq(clean_output)
      end
    end
  end
end

private def build_partitioned_program_with(directory, label, source = PARTITION_RECORDS_PROGRAM, *,
                                           release_units = 4, n_threads = 8, release_partition_workers : Int32? = nil,
                                           release_partition_fibers : Bool? = nil,
                                           memory_budget : Crystal::MemoryBudget? = Crystal::MemoryBudget.parse("64G"),
                                           & : Crystal::Compiler ->) : Crystal::Compiler
  program = File.join(directory, "program.cr")
  File.write(program, source)
  Dir.mkdir_p(File.join(directory, label))

  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.release_units = release_units
  compiler.release_islands = false
  compiler.n_threads = n_threads
  compiler.release_partition_workers = release_partition_workers
  compiler.release_partition_fibers = release_partition_fibers
  compiler.memory_budget = memory_budget if memory_budget
  compiler.debug = Crystal::Debug::None
  yield compiler
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, source), executable_of(directory, label))
  compiler
end

describe "Compiler#release_partition_fibers?" do
  it "is on for CRYSTAL_RELEASE_PARTITION_FIBERS=1 only, honors the setter, and leaves the build identity as it is" do
    with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": nil) { Crystal::Compiler.new.release_partition_fibers?.should be_false }
    {"", "0", "true", "yes", " 1"}.each do |value|
      with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": value) { Crystal::Compiler.new.release_partition_fibers?.should be_false }
    end
    with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1") { Crystal::Compiler.new.release_partition_fibers?.should be_true }

    with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1") do
      compiler = Crystal::Compiler.new
      compiler.release_partition_fibers = false
      compiler.release_partition_fibers?.should be_false
      compiler.release_partition_fibers = nil
      compiler.release_partition_fibers?.should be_true
    end
    with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": nil) do
      compiler = Crystal::Compiler.new
      compiler.release_partition_fibers = true
      compiler.release_partition_fibers?.should be_true
      compiler.release_partition_fibers = nil
      compiler.release_partition_fibers?.should be_false
    end

    identity = with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": nil) { Crystal::Compiler.new.build_shape_identity }
    with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1") { Crystal::Compiler.new.build_shape_identity.should eq(identity) }
    compiler = Crystal::Compiler.new
    compiler.release_partition_fibers = true
    compiler.build_shape_identity.should eq(identity)
  end
end

describe "Compiler release partition workers" do
  it "builds the same objects and executable on threads of their own as on fibers of the default context (CRYSTAL_RELEASE_PARTITION_FIBERS=1)" do
    with_tempfile("release_partition_workers_threads") do |directory|
      Dir.mkdir_p(directory)
      {% if !flag?(:without_mt) && Fiber.has_constant?(:ExecutionContext) %}
        threads_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(8)
        fibers_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(8)
        begin
          FileUtils.rm_rf(program_cache_directory(directory))
          threads = with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": nil) do
            build_partitioned_program_with(directory, "threads") do |compiler|
              compiler.release_partition_thread_pool = threads_pool
            end
          end
          unit_with_partitions(threads).partition_count.should eq(4)
          threads_pool.thread_count.should eq(4)
          threads_pool.outstanding_job_count.should eq(0)
          threads_objects = partition_objects(directory)
          threads_times = partition_object_modification_times(directory)

          # Flipping to fibers keeps every partition record and object on an unchanged build.
          reused_on_fibers = with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1") do
            build_partitioned_program_with(directory, "fibers_reused") do |compiler|
              compiler.release_partition_thread_pool = fibers_pool
            end
          end
          unit_with_partitions(reused_on_fibers).reused_partition_count.should eq(4)
          partition_object_modification_times(directory).should eq(threads_times)
          fibers_pool.thread_count.should eq(0)

          FileUtils.rm_rf(program_cache_directory(directory))
          fibers = with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1") do
            build_partitioned_program_with(directory, "fibers") do |compiler|
              compiler.release_partition_thread_pool = fibers_pool
            end
          end
          unit_with_partitions(fibers).partition_count.should eq(4)
          fibers_pool.thread_count.should eq(0)
          partition_objects(directory).should eq(threads_objects)
          File.read(executable_of(directory, "fibers")).should eq(File.read(executable_of(directory, "threads")))
          Process.capture(executable_of(directory, "threads")).should eq(PARTITION_RECORDS_OUTPUT)
        ensure
          threads_pool.close
          fibers_pool.close
        end
      {% else %}
        FileUtils.rm_rf(program_cache_directory(directory))
        threads = with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": nil) { build_partitioned_program(directory, "threads") }
        unit_with_partitions(threads).partition_count.should eq(4)
        threads_objects = partition_objects(directory)

        FileUtils.rm_rf(program_cache_directory(directory))
        fibers = with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1") { build_partitioned_program(directory, "fibers") }
        unit_with_partitions(fibers).partition_count.should eq(4)
        partition_objects(directory).should eq(threads_objects)
        File.read(executable_of(directory, "fibers")).should eq(File.read(executable_of(directory, "threads")))
        Process.capture(executable_of(directory, "threads")).should eq(PARTITION_RECORDS_OUTPUT)
      {% end %}
    end
  end

  {% if !flag?(:without_mt) && Fiber.has_constant?(:ExecutionContext) %}
    describe Crystal::Compiler::ReleasePartitionThreadPool do
      it "rejects caps below 1 and enforces one under the cap, at the cap, and one over the cap" do
        expect_raises(ArgumentError, "at least 1") { Crystal::Compiler::ReleasePartitionThreadPool.new(0) }
        expect_raises(ArgumentError, "at least 1") { Crystal::Compiler::ReleasePartitionThreadPool.new(-1) }

        # Smallest valid cap: 1.
        small_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(1)
        begin
          started = Channel(Bool).new(1)
          release = Channel(Nil).new(1)
          workers = WaitGroup.new
          small_pool.run(workers) do
            started.send(Fiber::ExecutionContext.current.is_a?(Fiber::ExecutionContext::Isolated))
            release.receive
          end
          started.receive.should be_true
          small_pool.thread_count.should eq(1)
          small_pool.outstanding_job_count.should eq(1)

          expect_raises(Crystal::Compiler::ReleasePartitionThreadPool::CapacityExceededError, "cap of 1") do
            small_pool.run(workers) { }
          end
          small_pool.thread_count.should eq(1)
          small_pool.outstanding_job_count.should eq(1)

          release.send(nil)
          workers.wait
          small_pool.outstanding_job_count.should eq(0)
        ensure
          small_pool.close
        end

        # Cap of 3: one under (2), at the cap (3), and one over (4, refused).
        pool = Crystal::Compiler::ReleasePartitionThreadPool.new(3)
        begin
          # One under the cap: 2 concurrent jobs.
          started = Channel(Bool).new(3)
          release = Channel(Nil).new(3)
          workers = WaitGroup.new
          2.times do
            pool.run(workers) do
              started.send(Fiber::ExecutionContext.current.is_a?(Fiber::ExecutionContext::Isolated))
              release.receive
            end
          end
          2.times { started.receive.should be_true }
          pool.thread_count.should eq(2)
          pool.outstanding_job_count.should eq(2)
          2.times { release.send(nil) }
          workers.wait
          pool.outstanding_job_count.should eq(0)
          pool.thread_count.should eq(2)

          # At the cap (3 concurrent jobs) and one over (4th refused).
          workers = WaitGroup.new
          3.times do
            pool.run(workers) do
              started.send(Fiber::ExecutionContext.current.is_a?(Fiber::ExecutionContext::Isolated))
              release.receive
            end
          end
          3.times { started.receive.should be_true }
          pool.thread_count.should eq(3)
          pool.outstanding_job_count.should eq(3)

          expect_raises(Crystal::Compiler::ReleasePartitionThreadPool::CapacityExceededError, "cap of 3") do
            pool.run(workers) { }
          end
          pool.thread_count.should eq(3)
          pool.outstanding_job_count.should eq(3)

          3.times { release.send(nil) }
          workers.wait
          pool.outstanding_job_count.should eq(0)
          pool.thread_count.should eq(3)

          # Pool remains usable and reuses an idle thread after a refusal.
          ran = Channel(Bool).new(1)
          followup = WaitGroup.new
          pool.run(followup) { ran.send(true) }
          ran.receive.should be_true
          followup.wait
          pool.thread_count.should eq(3)
          pool.outstanding_job_count.should eq(0)
        ensure
          pool.close
        end
      end

      it "sizes threads by --threads and @partition_worker_count, reuses them across builds, keeps extra threads idle, and honors the pool cap" do
        with_tempfile("release_partition_pool_sizing") do |directory|
          Dir.mkdir_p(directory)
          pool = Crystal::Compiler::ReleasePartitionThreadPool.new(8)
          workers_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(4)
          capped_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(2)
          begin
            # Smallest partitioned count (2): starts 2 threads and reuses them on a second build.
            FileUtils.rm_rf(program_cache_directory(directory))
            two_first = build_partitioned_program_with(directory, "two_first", release_units: 2, n_threads: 8, release_partition_fibers: false) do |compiler|
              compiler.release_partition_thread_pool = pool
            end
            unit_with_partitions(two_first).partition_count.should eq(2)
            unit_with_partitions(two_first).partition_worker_count.should eq(2)
            pool.thread_count.should eq(2)
            pool.outstanding_job_count.should eq(0)
            Process.capture(executable_of(directory, "two_first")).should eq(PARTITION_RECORDS_OUTPUT)

            FileUtils.rm_rf(program_cache_directory(directory))
            build_partitioned_program_with(directory, "two_second", release_units: 2, n_threads: 8, release_partition_fibers: false) do |compiler|
              compiler.release_partition_thread_pool = pool
            end
            pool.thread_count.should eq(2)
            pool.outstanding_job_count.should eq(0)

            # Four partitions with --threads 2: stays at 2 threads, never 4.
            FileUtils.rm_rf(program_cache_directory(directory))
            four_on_two = build_partitioned_program_with(directory, "four_on_two", release_units: 4, n_threads: 2, release_partition_fibers: false) do |compiler|
              compiler.release_partition_thread_pool = pool
            end
            unit_with_partitions(four_on_two).partition_count.should eq(4)
            unit_with_partitions(four_on_two).partition_worker_count.should eq(2)
            pool.thread_count.should eq(2)
            objects_on_two = partition_objects(directory)
            Process.capture(executable_of(directory, "four_on_two")).should eq(PARTITION_RECORDS_OUTPUT)

            # Four partitions with --threads 8: grows pool from 2 to 4 and matches objects.
            FileUtils.rm_rf(program_cache_directory(directory))
            four_on_eight = build_partitioned_program_with(directory, "four_on_eight", release_units: 4, n_threads: 8, release_partition_fibers: false) do |compiler|
              compiler.release_partition_thread_pool = pool
            end
            unit_with_partitions(four_on_eight).partition_worker_count.should eq(4)
            pool.thread_count.should eq(4)
            partition_objects(directory).should eq(objects_on_two)

            # A later build needing fewer threads reuses 2 while the extra 2 sit idle.
            FileUtils.rm_rf(program_cache_directory(directory))
            later_two = build_partitioned_program_with(directory, "later_two", release_units: 4, n_threads: 2, release_partition_fibers: false) do |compiler|
              compiler.release_partition_thread_pool = pool
            end
            unit_with_partitions(later_two).partition_worker_count.should eq(2)
            pool.thread_count.should eq(4)
            pool.outstanding_job_count.should eq(0)

            # --release-partition-workers also sizes the pool.
            FileUtils.rm_rf(program_cache_directory(directory))
            explicit_workers = build_partitioned_program_with(directory, "explicit_workers", release_units: 4, n_threads: 8, release_partition_workers: 2, release_partition_fibers: false) do |compiler|
              compiler.release_partition_thread_pool = workers_pool
            end
            unit_with_partitions(explicit_workers).partition_worker_count.should eq(2)
            workers_pool.thread_count.should eq(2)
            workers_pool.outstanding_job_count.should eq(0)

            # A pool cap smaller than @partition_worker_count clamps the build's workers to the cap.
            FileUtils.rm_rf(program_cache_directory(directory))
            capped = build_partitioned_program_with(directory, "capped", release_units: 4, n_threads: 8, release_partition_fibers: false) do |compiler|
              compiler.release_partition_thread_pool = capped_pool
            end
            unit_with_partitions(capped).partition_worker_count.should eq(2)
            capped_pool.thread_count.should eq(2)
            capped_pool.outstanding_job_count.should eq(0)
            partition_objects(directory).should eq(objects_on_two)

            # The shared process-wide pool reuses threads across two builds in one process.
            shared_pool = Crystal::Compiler::ReleasePartitionThreadPool.shared
            FileUtils.rm_rf(program_cache_directory(directory))
            build_partitioned_program_with(directory, "shared_first", release_units: 4, n_threads: 4, release_partition_fibers: false) { }
            shared_count_after_first = shared_pool.thread_count
            shared_count_after_first.should be >= 4
            shared_count_after_first.should be <= Crystal::Compiler::ReleasePartitionThreadPool::MAXIMUM_THREAD_COUNT

            FileUtils.rm_rf(program_cache_directory(directory))
            build_partitioned_program_with(directory, "shared_second", release_units: 4, n_threads: 4, release_partition_fibers: false) { }
            shared_pool.thread_count.should eq(shared_count_after_first)
            shared_pool.outstanding_job_count.should eq(0)
          ensure
            pool.close
            workers_pool.close
            capped_pool.close
          end
        end
      end

      it "does not inflate counters or wedge live workers when thread creation raises partway through a wave" do
        # Pool level: 2 threads start, 3rd raises.
        started_threads = 0
        unit_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(4) do |name, body|
          started_threads += 1
          raise RuntimeError.new("simulated thread creation failure") if started_threads >= 3
          Fiber::ExecutionContext::Isolated.new(name, &body)
          nil
        end
        begin
          started = Channel(Nil).new(2)
          release = Channel(Nil).new(2)
          workers = WaitGroup.new
          2.times do
            unit_pool.run(workers) do
              started.send(nil)
              release.receive
            end
          end
          2.times { started.receive }
          unit_pool.thread_count.should eq(2)
          unit_pool.outstanding_job_count.should eq(2)

          expect_raises(RuntimeError, "simulated thread creation failure") do
            unit_pool.run(workers) { }
          end
          unit_pool.thread_count.should eq(2)
          unit_pool.outstanding_job_count.should eq(2)

          2.times { release.send(nil) }
          workers.wait
          unit_pool.thread_count.should eq(2)
          unit_pool.outstanding_job_count.should eq(0)

          # Surviving 2 threads still accept and finish jobs without wedging.
          followup = WaitGroup.new(1)
          completed = Channel(Int32).new(2)
          2.times do |index|
            unit_pool.run(followup) { completed.send(index) }
          end
          followup.done
          followup.wait
          [completed.receive, completed.receive].sort.should eq([0, 1])
          unit_pool.thread_count.should eq(2)
          unit_pool.outstanding_job_count.should eq(0)
        ensure
          unit_pool.close
        end

        # Compiler level: starting the 3rd worker of a 4-partition build raises;
        # already-started Wave 1 workers drain cleanly before plan/partition
        # disposal, and a subsequent 2-thread build reuses the 2 surviving threads.
        with_tempfile("release_partition_pool_partial_start_failure") do |directory|
          Dir.mkdir_p(directory)
          compiler_starts = 0
          compiler_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(4) do |name, body|
            compiler_starts += 1
            raise RuntimeError.new("simulated partition thread failure") if compiler_starts >= 3
            Fiber::ExecutionContext::Isolated.new(name, &body)
            nil
          end
          begin
            FileUtils.rm_rf(program_cache_directory(directory))
            expect_raises(RuntimeError, "simulated partition thread failure") do
              build_partitioned_program_with(directory, "failed", release_units: 4, n_threads: 4, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = compiler_pool
              end
            end
            compiler_pool.thread_count.should eq(2)
            compiler_pool.outstanding_job_count.should eq(0)

            FileUtils.rm_rf(program_cache_directory(directory))
            recovered = build_partitioned_program_with(directory, "recovered", release_units: 4, n_threads: 2, release_partition_fibers: false) do |compiler|
              compiler.release_partition_thread_pool = compiler_pool
            end
            unit_with_partitions(recovered).partition_worker_count.should eq(2)
            compiler_pool.thread_count.should eq(2)
            compiler_pool.outstanding_job_count.should eq(0)
            Process.capture(executable_of(directory, "recovered")).should eq(PARTITION_RECORDS_OUTPUT)
          ensure
            compiler_pool.close
          end
        end
      end
    end
  {% end %}

  {% unless flag?(:without_mt) %}
    it "rolls back the wait group and waits for started fibers when fiber creation raises partway through a wave" do
      # Wave level: 2 fibers start, 3rd fiber launch raises; both started
      # fibers finish cleanly before the error propagates.
      compiler = Crystal::Compiler.new
      launch_count = 0
      started = Channel(Nil).new(2)
      release = Channel(Nil).new(2)
      completed_count = Atomic(Int32).new(0)
      aborted = false
      compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) do
        launch_count += 1
        if launch_count >= 3
          2.times { started.receive }
          raise RuntimeError.new("simulated fiber creation failure")
        end
        ::spawn(&body)
        nil
      end

      expect_raises(RuntimeError, "simulated fiber creation failure") do
        Crystal::Compiler.run_worker_wave(4, -> do
          aborted = true
          2.times { release.send(nil) }
          nil
        end) do |workers|
          compiler.spawn_partition_fiber(workers) do
            started.send(nil)
            release.receive
            completed_count.add(1)
          end
        end
      end
      aborted.should be_true
      completed_count.get.should eq(2)

      # Compiler level: starting the 3rd fiber of a 4-partition build raises;
      # already-started Wave 1 fibers finish before plan/partition disposal,
      # and a follow-up fibers build succeeds.
      with_tempfile("release_partition_fiber_partial_start_failure") do |directory|
        Dir.mkdir_p(directory)
        compiler_launches = 0
        active_fibers = Atomic(Int32).new(0)
        started_fibers = Atomic(Int32).new(0)
        FileUtils.rm_rf(program_cache_directory(directory))
        expect_raises(RuntimeError, "simulated partition fiber failure") do
          build_partitioned_program_with(directory, "failed_fibers", release_units: 4, n_threads: 4, release_partition_fibers: true) do |each_compiler|
            each_compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) do
              compiler_launches += 1
              raise RuntimeError.new("simulated partition fiber failure") if compiler_launches >= 3
              started_fibers.add(1)
              active_fibers.add(1)
              ::spawn do
                begin
                  body.call
                ensure
                  active_fibers.sub(1)
                end
              end
              nil
            end
          end
        end
        started_fibers.get.should eq(2)
        active_fibers.get.should eq(0)

        FileUtils.rm_rf(program_cache_directory(directory))
        recovered = build_partitioned_program_with(directory, "recovered_fibers", release_units: 4, n_threads: 4, release_partition_fibers: true) { }
        unit_with_partitions(recovered).partition_count.should eq(4)
        Process.capture(executable_of(directory, "recovered_fibers")).should eq(PARTITION_RECORDS_OUTPUT)
      end
    end

    it "holds the wave wait group sentinel so immediate worker completion during registration never wakes early" do
      compiler = Crystal::Compiler.new
      200.times do
        pending = Channel(Int32).new(8)
        8.times { |index| pending.send(index) }
        pending.close
        processed = Atomic(Int32).new(0)
        Crystal::Compiler.run_worker_wave(8) do |workers|
          compiler.spawn_partition_fiber(workers) do
            while pending.receive?
              processed.add(1)
            end
          end
        end
        processed.get.should eq(8)
      end

      {% if Fiber.has_constant?(:ExecutionContext) %}
        pool = Crystal::Compiler::ReleasePartitionThreadPool.new(4)
        begin
          200.times do
            pending = Channel(Int32).new(4)
            4.times { |index| pending.send(index) }
            pending.close
            processed = Atomic(Int32).new(0)
            Crystal::Compiler.run_worker_wave(4) do |workers|
              pool.run(workers) do
                while pending.receive?
                  processed.add(1)
                end
              end
            end
            processed.get.should eq(4)
            pool.outstanding_job_count.should eq(0)
          end
          pool.thread_count.should be <= 4
        ensure
          pool.close
        end
      {% end %}
    end
  {% end %}
end
