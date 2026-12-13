require "../../spec_helper"
require "../../support/env"
{% if !flag?(:without_mt) && Fiber.has_constant?(:ExecutionContext) %}
  require "crystal/system/thread_wait_group"
{% end %}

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

# Ask the same LLVM extension as Compiler#release_parts_for. LLVM before
# version 17 cannot split even an empty module.
private def can_split_release_fixture? : Bool
  {% unless flag?(:without_mt) %}
    return false unless LLVM.multithreaded?
  {% end %}
  context = LLVM::Context.new
  begin
    context.new_module("partition fixture").can_be_split?
  ensure
    context.dispose
  end
end

describe "#release_module_bitcode?" do
  context "at the boundary of the environment switch" do
    it "accepts exactly 1" do
      with_env("CRYSTAL_RELEASE_MODULE_BC": "1") { Crystal::Compiler.new.release_module_bitcode?.should be_true }
    end
  end

  context "just past the boundary of the environment switch" do
    it "refuses decorated values and defaults off when missing" do
      with_env("CRYSTAL_RELEASE_MODULE_BC": "1 ") { Crystal::Compiler.new.release_module_bitcode?.should be_false }
      with_env("CRYSTAL_RELEASE_MODULE_BC": nil) { Crystal::Compiler.new.release_module_bitcode?.should be_false }
    end
  end

  it "is on for CRYSTAL_RELEASE_MODULE_BC=1 only, and leaves the build identity as it is" do
    with_env("CRYSTAL_RELEASE_MODULE_BC": nil) { Crystal::Compiler.new.release_module_bitcode?.should be_false }
    {"", "0", "true", "yes", " 1"}.each do |value|
      with_env("CRYSTAL_RELEASE_MODULE_BC": value) { Crystal::Compiler.new.release_module_bitcode?.should be_false }
    end
    with_env("CRYSTAL_RELEASE_MODULE_BC": "1") { Crystal::Compiler.new.release_module_bitcode?.should be_true }

    identity = with_env("CRYSTAL_RELEASE_MODULE_BC": nil) { Crystal::Compiler.new.build_shape_identity }
    with_env("CRYSTAL_RELEASE_MODULE_BC": "1") { Crystal::Compiler.new.build_shape_identity.should eq(identity) }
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

  if can_split_release_fixture?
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

    it "keeps every partition and skips the link on the first --incremental rebuild after a clean build, matching clean objects and executable" do
      with_tempfile("release_partition_records_incremental_link") do |directory|
        Dir.mkdir_p(directory)
        # A comment reworded on its own line moves no line and changes no code.
        source = PARTITION_RECORDS_PROGRAM.sub("LOOKUP = ", "# The lookup table.\nLOOKUP = ")
        reworded_source = source.sub("# The lookup table.", "# The table the program looks names up in.")
        reworded_source.should_not eq(source)

        FileUtils.rm_rf(program_cache_directory(directory))
        build_partitioned_program(directory, "clean", reworded_source, incremental: true)
        clean_objects = partition_objects(directory)
        clean_executable = File.read(executable_of(directory, "clean"))

        FileUtils.rm_rf(program_cache_directory(directory))
        build_partitioned_program(directory, "incremental", source, incremental: true)
        executable_info = File.info(executable_of(directory, "incremental"))
        object_times = partition_object_modification_times(directory)

        reworded = build_partitioned_program(directory, "incremental", reworded_source, incremental: true)
        reworded.compilation_skipped?.should be_false
        unit_with_partitions(reworded).reused_partition_count.should eq(4)
        reworded.link_skipped?.should be_true
        whole_module_cache_files(directory).should be_empty
        partition_object_modification_times(directory).should eq(object_times)
        File.info(executable_of(directory, "incremental")).modification_time.should eq(executable_info.modification_time)
        partition_objects(directory).should eq(clean_objects)
        File.read(executable_of(directory, "incremental")).should eq(clean_executable)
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

    it "keeps only partition records in an --incremental build too, and after a body edit rebuilds the changed partitions into the objects of a clean build" do
      with_tempfile("release_partition_records_incremental") do |directory|
        Dir.mkdir_p(directory)
        # Editing Counter.bump (marked NoInline) changes only its partition,
        # leaving the other partitions reusable while requiring a relink.
        edited_source = PARTITION_RECORDS_PROGRAM.sub("@@count += 1", "@@count += 10")
        edited_source.should_not eq(PARTITION_RECORDS_PROGRAM)
        edited_output = PARTITION_RECORDS_OUTPUT.sub("5\n", "50\n")

        FileUtils.rm_rf(program_cache_directory(directory))
        build_partitioned_program(directory, "clean", edited_source, incremental: true)
        clean_objects = partition_objects(directory)
        clean_executable = File.read(executable_of(directory, "clean"))

        FileUtils.rm_rf(program_cache_directory(directory))
        build_partitioned_program(directory, "incremental", incremental: true)
        whole_module_cache_files(directory).should be_empty
        partition_record_count(directory).should eq(4)

        edited = build_partitioned_program(directory, "incremental", edited_source, incremental: true)
        edited.compilation_skipped?.should be_false
        whole_module_cache_files(directory).should be_empty
        reused_partition_count = unit_with_partitions(edited).reused_partition_count
        reused_partition_count.should be > 0
        reused_partition_count.should be < 4
        # A rebuilt partition is a new object, so the program is linked again.
        edited.link_skipped?.should be_false
        partition_objects(directory).should eq(clean_objects)
        File.read(executable_of(directory, "incremental")).should eq(clean_executable)
        Process.capture(executable_of(directory, "incremental")).should eq(edited_output)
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
end

private alias PartitionStage = Crystal::Compiler::ReleasePartitionStage
private alias TrackedPartition = Crystal::Compiler::CompilationUnit::ReleasePartition

private def disposed_partition?(partition : TrackedPartition, context : LLVM::Context) : Bool
  context.@disposed && partition.@context.nil? && partition.@llvm_mod.nil?
end

class RestoreDependencyBeforeCacheSave < Crystal::ProgressTracker
  getter? restored = false

  def initialize(@path : String, @replace_existing : Bool = false)
  end

  def stage(name : String, *, started_at : Time? = nil, & : -> T) : T forall T
    if name == "Cache save" && !@restored
      if @replace_existing
        raise "missing original dependency" unless File.read(@path) == "puts 12\n"
        modified = File.info(@path).modification_time
        File.write(@path, "puts 73\n")
        File.touch(@path, modified)
      else
        raise "helper should be absent at cache save" if File.exists?(@path)
        File.write(@path, "puts 73\n")
      end
      @restored = true
    end
    super(name, started_at: started_at) { yield }
  end
end

class RaisingPartitionLogOutput < IO
  getter? attempted = false

  def read(slice : Bytes) : Int32
    raise IO::Error.new("write only")
  end

  def write(slice : Bytes) : Nil
    @attempted = true
    raise IO::Error.new("partition log failed")
  end
end

private class UnprintablePartitionError < Exception
  getter? attempted = false

  def inspect_with_backtrace(io : IO) : Nil
    @attempted = true
    raise RuntimeError.new("simulated formatter failure")
  end
end

private def build_partitioned_program_with(directory : String, label : String, *,
                                           release_units : UInt8 = 4, n_threads : UInt8 = 8, release_partition_workers : UInt8? = nil,
                                           release_partition_fibers : Bool? = nil,
                                           & : Crystal::Compiler ->) : Crystal::Compiler
  source = PARTITION_RECORDS_PROGRAM
  program = File.join(directory, "program.cr")
  File.write(program, source)
  Dir.mkdir_p(File.join(directory, label))

  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.release_module_bitcode = false
  compiler.release_units = release_units.to_i
  compiler.release_islands = false
  compiler.n_threads = n_threads.to_i
  compiler.release_partition_workers = release_partition_workers.try(&.to_i)
  compiler.release_partition_fibers = release_partition_fibers
  compiler.memory_budget = Crystal::MemoryBudget.parse("64G")
  compiler.debug = Crystal::Debug::None
  yield compiler
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, source), executable_of(directory, label))
  compiler
end

describe "#release_partition_fibers?" do
  context "at the boundary of the environment switch" do
    it "accepts exactly 1" do
      with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1") { Crystal::Compiler.new.release_partition_fibers?.should be_true }
    end
  end

  context "just past the boundary of the environment switch" do
    it "refuses decorated values and defaults off when missing" do
      with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1 ") { Crystal::Compiler.new.release_partition_fibers?.should be_false }
      with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": nil) { Crystal::Compiler.new.release_partition_fibers?.should be_false }
    end
  end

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

{% if !flag?(:without_mt) && Fiber.has_constant?(:ExecutionContext) %}
  describe Crystal::Compiler::ReleasePartitionThreadPool do
    it "contains a synchronous backend write failure, runs the next job and closes the dispatcher" do
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(1)
      begin
        backend = pool.@failure_log.backend
        raise "expected a dedicated IO backend" unless backend.is_a?(::Log::IOBackend)
        backend.dispatcher.should be_a(::Log::SyncDispatcher)
        output = RaisingPartitionLogOutput.new
        backend.io = output
        complete = Channel(Nil).new(2)
        workers = WaitGroup.new
        ::spawn do
          pool.run(workers) { raise RuntimeError.new("worker failed") }
          workers.wait
          complete.send(nil)
          pool.run(workers) { complete.send(nil) }
          workers.wait
          backend.close
          complete.close
        end
        2.times do
          select
          when complete.receive
          when timeout(10.seconds)
            fail "reporting prevented worker progress"
          end
        end
        select
        when complete.receive?
          complete.closed?.should be_true
        when timeout(10.seconds)
          fail "dispatcher shutdown stalled"
        end
        output.attempted?.should be_true
        pool.thread_count.should eq(1)
        pool.outstanding_job_count.should eq(0)
      ensure
        pool.close
      end
    end

    it "cancels a launched worker if its starter raises before admission" do
      attempts = 0_u8
      started = Thread::WaitGroup.new(1)
      retired = Channel(Exception?).new(2)
      failure = RuntimeError.new("starter failed after launch")
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(1) do |label, body|
        attempts += 1
        first = attempts == 1
        Fiber::ExecutionContext::Isolated.new(label) do
          begin
            started.done if first
            body.call
            retired.send(nil)
          rescue ex
            retired.send(ex)
          end
        end
        if first
          started.wait(10.seconds) { raise "startup not observed" }
          raise failure
        end
        nil
      end
      begin
        workers = WaitGroup.new
        pool.thread_count.should eq(0)
        observed = expect_raises(RuntimeError) do
          pool.run(workers) { raise "rejected job ran" }
        end
        observed.should be(failure)
        workers.@counter.get.should eq(0)
        select
        when error = retired.receive
          raise error if error
        when timeout(10.seconds)
          fail "unadmitted worker did not exit"
        end
        pool.thread_count.should eq(0)
        pool.outstanding_job_count.should eq(0)
        ran = false
        pool.run(workers) { ran = true }.should eq(0)
        workers.wait
        ran.should be_true
        pool.thread_count.should eq(1)
        pool.outstanding_job_count.should eq(0)
        pool.close
        select
        when error = retired.receive
          raise error if error
        when timeout(10.seconds)
          fail "replacement worker did not exit"
        end
        pool.thread_count.should eq(0)
      ensure
        pool.close
      end
    end

    it "cancels deferred startup and refuses an inline worker without leaking capacity" do
      queued = [] of Proc(Nil)
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(1) do |_label, body|
        if queued.empty?
          queued << body
          raise RuntimeError.new("rejected before startup")
        end
        body.call
      end
      begin
        workers = WaitGroup.new
        expect_raises(RuntimeError) { pool.run(workers) { } }.message.should eq("rejected before startup")
        late = Channel(Exception?).new(1)
        ::spawn do
          begin
            queued.first.call
            late.send(nil)
          rescue ex
            late.send(ex)
          end
        end
        select
        when error = late.receive
          raise error if error
        when timeout(10.seconds)
          fail "deferred worker did not retire"
        end
        pool.thread_count.should eq(0)
        expect_raises(ArgumentError) { pool.run(workers) { } }.message.should eq("release partition workers must start in a separate fiber")
        workers.@counter.get.should eq(0)
        pool.outstanding_job_count.should eq(0)
        pool.thread_count.should eq(0)
      ensure
        pool.close
      end
    end

    it "admits slots 0 through 63, rejects job 65, reuses slot 63 and retires all workers" do
      # Controlled fibers exercise all 64 live slots with the real worker
      # loop and job channels without reserving 64 operating system threads.
      exited = Channel(Nil).new(64)
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(64) do |label, body|
        ::spawn(name: label) do
          body.call
          exited.send(nil)
        end
        nil
      end
      started = Channel(Nil).new(64)
      release = Channel(Nil).new
      workers = WaitGroup.new(1)
      begin
        pool.thread_count.should eq(0)
        64_u8.times do |slot|
          pool.run(workers) do
            started.send(nil)
            release.receive?
          end.should eq(slot)
          pool.thread_count.should eq(slot + 1)
          pool.outstanding_job_count.should eq(slot + 1)
        end
        64.times do
          select
          when started.receive
          when timeout(10.seconds)
            fail "worker did not start"
          end
        end
        refusal = expect_raises(Crystal::Compiler::ReleasePartitionThreadPool::CapacityExceededError) do
          pool.run(workers) { raise "excess job ran" }
        end
        refusal.message.should eq("Release partition thread pool reached its cap of 64 threads")
        pool.thread_count.should eq(64)
        pool.outstanding_job_count.should eq(64)
        workers.@counter.get.should eq(65)
        release.close
        workers.done
        workers.wait
        pool.outstanding_job_count.should eq(0)
        pool.run(workers, preferred_slot: 63) { }.should eq(63)
        workers.wait
        pool.run(workers, preferred_slot: 64) { }.should eq(0)
        workers.wait
        pool.thread_count.should eq(64)
        pool.close
        64.times do
          select
          when exited.receive
          when timeout(10.seconds)
            fail "worker did not retire"
          end
        end
        pool.thread_count.should eq(0)
        pool.outstanding_job_count.should eq(0)
      ensure
        release.close
        pool.close
      end
    end

    it "keeps the same worker available after the job and its exception formatter both raise" do
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(1)
      begin
        failure = UnprintablePartitionError.new
        workers = WaitGroup.new
        threads = Channel(UInt64).new(2)
        slot = pool.run(workers) do
          threads.send(Thread.current.object_id)
          raise failure
        end
        workers.wait
        failure.attempted?.should be_true
        pool.thread_count.should eq(1)
        pool.outstanding_job_count.should eq(0)
        pool.run(workers) { threads.send(Thread.current.object_id) }.should eq(slot)
        workers.wait
        threads.receive.should eq(threads.receive)
        pool.outstanding_job_count.should eq(0)
      ensure
        pool.close
      end
    end

    it "closes admission during a job, balances rejected work, drains and retires the last worker" do
      exited = Channel(Nil).new(1)
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(1) do |name, body|
        Fiber::ExecutionContext::Isolated.new(name) do
          body.call
          exited.send(nil)
        end
        nil
      end
      release = Channel(Nil).new
      started = Channel(Nil).new(1)
      completed = Channel(Bool).new(1)
      accepted = WaitGroup.new
      rejected = WaitGroup.new
      begin
        pool.thread_count.should eq(0)
        pool.run(accepted) do
          started.send(nil)
          release.receive?
          completed.send(true)
        end.should eq(0)
        started.receive
        pool.outstanding_job_count.should eq(1)
        pool.close
        pool.close
        expect_raises(Channel::ClosedError) { pool.run(rejected) { raise "closed pool ran a job" } }.message.should eq("Channel is closed")
        rejected.wait
        pool.thread_count.should eq(1)
        pool.outstanding_job_count.should eq(1)
        release.close
        accepted.wait
        completed.receive.should be_true
        exited.receive
        pool.outstanding_job_count.should eq(0)
        pool.thread_count.should eq(0)
        expect_raises(Channel::ClosedError) { pool.run { raise "retired worker ran a job" } }.message.should eq("Channel is closed")
      ensure
        release.close
        pool.close
      end
    end

    it "rejects constructor caps below one" do
      expect_raises(ArgumentError) { Crystal::Compiler::ReleasePartitionThreadPool.new(0) }.message.should eq("Release partition thread pool cap must be at least 1 and at most 64, got 0")
      expect_raises(ArgumentError) { Crystal::Compiler::ReleasePartitionThreadPool.new(-1) }.message.should eq("Release partition thread pool cap must be at least 1 and at most 64, got -1")
    end

    it "balances rejected dispatch at the smallest cap" do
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

        error = expect_raises(Crystal::Compiler::ReleasePartitionThreadPool::CapacityExceededError) do
          small_pool.run(workers) { }
        end
        error.message.should eq("Release partition thread pool reached its cap of 1 threads")
        small_pool.thread_count.should eq(1)
        small_pool.outstanding_job_count.should eq(1)

        release.send(nil)
        workers.wait
        small_pool.outstanding_job_count.should eq(0)
      ensure
        small_pool.close
      end
    end

    it "admits work below and at capacity and recovers after refusing the next job" do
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

        error = expect_raises(Crystal::Compiler::ReleasePartitionThreadPool::CapacityExceededError) do
          pool.run(workers) { }
        end
        error.message.should eq("Release partition thread pool reached its cap of 3 threads")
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

    it "returns each wave to its preferred slot even in a different dispatch order" do
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(3)
      begin
        wave1_started = Channel(Nil).new(3)
        wave1_release = Channel(Nil).new(3)
        wave1_threads = Array(UInt64).new(3, 0_u64)
        wave1_slots = Array(UInt8).new(3, UInt8::MAX)
        wave1_done = WaitGroup.new(1)
        3.times do |index|
          wave1_slots[index] = pool.run(wave1_done) do
            wave1_threads[index] = Thread.current.object_id
            wave1_started.send(nil)
            wave1_release.receive
          end
        end
        3.times { wave1_started.receive }
        3.times { wave1_release.send(nil) }
        wave1_done.done
        wave1_done.wait
        wave1_slots.sort.should eq([0_u8, 1_u8, 2_u8])
        wave1_threads.uniq.size.should eq(3)

        wave2_threads = Array(UInt64).new(3, 0_u64)
        wave2_done = WaitGroup.new(1)
        [2, 0, 1].each do |index|
          slot = pool.run(wave2_done, preferred_slot: wave1_slots[index].to_i) do
            wave2_threads[index] = Thread.current.object_id
          end
          slot.should eq(wave1_slots[index])
        end
        wave2_done.done
        wave2_done.wait
        wave2_threads.should eq(wave1_threads)
      ensure
        pool.close
      end
    end

    it "falls back to another slot while the preferred worker is occupied" do
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(2)
      begin
        busy_started = Channel(Nil).new(1)
        busy_release = Channel(Nil).new(1)
        fallback_wg = WaitGroup.new(1)
        busy_slot = pool.run(fallback_wg, preferred_slot: 0) do
          busy_started.send(nil)
          busy_release.receive
        end
        busy_slot.should eq(0)
        busy_started.receive
        fallback_slot = pool.run(fallback_wg, preferred_slot: 0) { }
        fallback_slot.should_not eq(0)
        busy_release.send(nil)
        fallback_wg.done
        fallback_wg.wait
      ensure
        pool.close
      end
    end

    it "validates signed preferences against the first and last live slots" do
      pool = Crystal::Compiler::ReleasePartitionThreadPool.new(3)
      begin
        gate = Channel(Nil).new
        seed = WaitGroup.new(1)
        3.times { pool.run(seed) { gate.receive? } }
        gate.close
        seed.done
        seed.wait
        neg_wg = WaitGroup.new(1)
        neg_slot = pool.run(neg_wg, preferred_slot: -1) { }
        neg_slot.should eq(0)
        neg_wg.done
        neg_wg.wait

        edge_wg = WaitGroup.new(1)
        pool.run(edge_wg, preferred_slot: 2) { }.should eq(2)
        edge_wg.done
        edge_wg.wait
        pool.outstanding_job_count.should eq(0)
        pool.run(edge_wg, preferred_slot: 3) { }.should eq(0)
        edge_wg.wait
        pool.thread_count.should eq(3)
        pool.outstanding_job_count.should eq(0)

        oob_wg = WaitGroup.new(1)
        oob_slot = pool.run(oob_wg, preferred_slot: 99) { }
        oob_slot.should eq(0)
        oob_wg.done
        oob_wg.wait
        pool.thread_count.should eq(3)
        pool.outstanding_job_count.should eq(0)
      ensure
        pool.close
      end
    end

    it "balances accepted jobs when the next thread creation fails" do
      # Pool level: 2 threads start, 3rd raises.
      started_threads = 0_u8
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
        completed = Channel(UInt8).new(2)
        2.times do |index|
          unit_pool.run(followup) { completed.send(index.to_u8) }
        end
        followup.done
        followup.wait
        [completed.receive, completed.receive].sort.should eq([0, 1])
        unit_pool.thread_count.should eq(2)
        unit_pool.outstanding_job_count.should eq(0)
      ensure
        unit_pool.close
      end
    end
  end
{% end %}

{% unless flag?(:without_mt) %}
  describe "Compiler worker registration" do
    it "joins accepted fibers when registration fails and runs locally at zero remote workers" do
      # Wave level: 2 fibers start, 3rd fiber launch raises; both started
      # fibers finish cleanly before the error propagates.
      compiler = Crystal::Compiler.new
      launch_count = 0_u8
      started = Channel(Nil).new(2)
      release = Channel(Nil).new(2)
      completed_count = Atomic(UInt8).new(0_u8)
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

      local_ran = false
      expect_raises(RuntimeError, "simulated fiber creation failure") do
        Crystal::Compiler.run_worker_wave(4, -> do
          aborted = true
          2.times { release.send(nil) }
          nil
        end, -> do
          local_ran = true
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
      local_ran.should be_false
      completed_count.get.should eq(2)

      # Zero remote workers: runs local_worker directly without touching spawner.
      zero_local_ran = false
      Crystal::Compiler.run_worker_wave(0, local_worker: -> do
        zero_local_ran = true
        nil
      end) do |_workers|
        raise "unreachable"
      end
      zero_local_ran.should be_true
    end

    it "joins a held worker before propagating the second worker's inline failure" do
      failure = RuntimeError.new("second inline worker failed")
      compiler = Crystal::Compiler.new
      held = Channel(Proc(Nil)).new(1)
      aborted = Channel(UInt8).new(1)
      result = Channel(Exception?).new(1)
      registrations = [] of WaitGroup
      completed = false
      compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) do
        if registrations.size == 1
          held.send(body)
        else
          body.call
        end
        nil
      end
      ::spawn do
        begin
          Crystal::Compiler.run_worker_wave(2, on_abort: -> do
            aborted.send(registrations.first.@counter.get.to_u8)
            nil
          end) do |workers, index|
            registrations << workers
            compiler.spawn_partition_fiber(workers) do
              raise failure if index == 1
              completed = true
            end
          end
          result.send(nil)
        rescue ex
          result.send(ex)
        end
      end

      callback = select
                 when body = held.receive
                   body
                 when timeout(10.seconds)
                   raise "first worker never registered"
                 end
      begin
        select
        when counter = aborted.receive
          counter.should eq(2)
        when timeout(10.seconds)
          fail "registration never aborted"
        end
        group = registrations.first
        deadline = Time.instant + 10.seconds
        while group.@counter.get > 1 && Time.instant < deadline
          Fiber.yield
        end
        group.@counter.get.should eq(1)
        completed.should be_false
        select
        when result.receive
          fail "cleanup ran before the held worker finished"
        else
        end
      ensure
        callback.call
      end
      select
      when error = result.receive
        error.should be(failure)
      when timeout(10.seconds)
        fail "failure was not propagated after cleanup"
      end
      completed.should be_true
      registrations.first.@counter.get.should eq(0)
    end

    it "balances inline failure, failure after completion, and a late callback after rejection exactly once" do
      compiler = Crystal::Compiler.new
      workers = WaitGroup.new(1)
      failure = RuntimeError.new("synchronous partition failure")
      compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) { body.call }
      raised = expect_raises(RuntimeError, "synchronous partition failure") do
        compiler.spawn_partition_fiber(workers) do
          workers.@counter.get.should eq(2)
          raise failure
        end
      end
      raised.should be(failure)
      workers.@counter.get.should eq(1)

      calls = 0_u8
      compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) : Nil do
        body.call
        raise RuntimeError.new("spawner failed after completion")
      end
      expect_raises(RuntimeError, "spawner failed after completion") do
        compiler.spawn_partition_fiber(workers) { calls += 1 }
      end
      calls.should eq(1)
      workers.@counter.get.should eq(1)

      queued = [] of Proc(Nil)
      compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) : Nil do
        queued << body
        raise RuntimeError.new("spawner rejected the callback")
      end
      expect_raises(RuntimeError, "spawner rejected the callback") do
        compiler.spawn_partition_fiber(workers) { calls += 1 }
      end
      workers.@counter.get.should eq(1)
      queued.first.call
      calls.should eq(1)
      workers.@counter.get.should eq(1)
      workers.done
      workers.@counter.get.should eq(0)
    end

    it "holds registration across a synchronous completion and joins the last accepted fiber" do
      compiler = Crystal::Compiler.new
      final_job = Channel(Proc(Nil)).new(1)
      completed = Channel(Nil).new(1)
      registrations = [] of WaitGroup
      counts = [] of UInt8
      compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) do
        if registrations.size == 1
          body.call
        else
          final_job.send(body)
        end
        nil
      end
      ::spawn do
        Crystal::Compiler.run_worker_wave(2) do |workers, index|
          registrations << workers
          counts << workers.@counter.get.to_u8
          compiler.spawn_partition_fiber(workers) do
            counts << workers.@counter.get.to_u8 if index == 0
          end
          counts << workers.@counter.get.to_u8
        end
        completed.send(nil)
      end
      job = select
            when body = final_job.receive
              body
            when timeout(10.seconds)
              raise "missing final worker registration"
            end
      workers = registrations.first
      begin
        deadline = Time.instant + 10.seconds
        while workers.@counter.get > 1 && Time.instant < deadline
          Fiber.yield
        end
        counts.should eq([1_u8, 2_u8, 1_u8, 1_u8, 2_u8])
        workers.@counter.get.should eq(1)
        select
        when completed.receive
          fail "wave completed with its last fiber still outstanding"
        else
        end
      ensure
        job.call
      end
      select
      when completed.receive
        workers.@counter.get.should eq(0)
      when timeout(10.seconds)
        fail "wave stayed blocked after the last worker completed"
      end
    end

    it "holds the wave wait group sentinel so immediate worker completion during registration never wakes early" do
      compiler = Crystal::Compiler.new
      200.times do
        pending = Channel(UInt8).new(8)
        8.times { |index| pending.send(index.to_u8) }
        pending.close
        processed = Atomic(UInt8).new(0_u8)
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
            pending = Channel(UInt8).new(4)
            4.times { |index| pending.send(index.to_u8) }
            pending.close
            processed = Atomic(UInt8).new(0_u8)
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
  end
{% end %}

# Disable discovery so each relative require goes through SemanticVisitor
# even when the compiler has already cached a clone of the parsed AST.
private def visit_incremental_helper(& : Crystal::Compiler, Crystal::Compiler::Source, String -> Nil) : Nil
  with_tempfile("semantic_visitor_digest") do |directory|
    Dir.mkdir_p(directory)
    program = File.join(directory, "program.cr")
    helper = File.join(File.realpath(directory), "helper.cr")
    source = "require \"./helper\"\n"
    File.write(program, source)
    compiler = Crystal::Compiler.new
    compiler.incremental = true
    compiler.prelude = "empty"
    with_env("CRYSTAL_PARALLEL_PARSE": "0") do
      yield compiler, Crystal::Compiler::Source.new(program, source), helper
    end
  end
end

describe Crystal::SemanticVisitor do
  describe "#visit" do
    it "records the required bytes on a parser miss and again on a cache hit" do
      visit_incremental_helper do |compiler, source, helper|
        content = "class FromHelper\nend\n"
        File.write(helper, content)
        compiler.top_level_semantic(source)
        compiler.parsed_source_digests[helper].should eq(Crystal::Digest::MD5.hexdigest(content))
        compiler.parsed_source_digests.clear
        compiler.top_level_semantic(source)
        compiler.parsed_source_digests[helper].should eq(Crystal::Digest::MD5.hexdigest(content))
      end
    end

    context "at the boundary of an empty required file" do
      it "keeps the digest of zero bytes" do
        visit_incremental_helper do |compiler, source, helper|
          File.write(helper, "")
          compiler.top_level_semantic(source)
          compiler.parsed_source_digests[helper].should eq(Crystal::Digest::MD5.hexdigest(""))
        end
      end
    end

    context "just past the boundary of a resolvable require" do
      it "reports the missing file and records no digest for it" do
        visit_incremental_helper do |compiler, source, helper|
          expect_raises(Crystal::CodeError, "can't find file './helper'") { compiler.top_level_semantic(source) }
          compiler.parsed_source_digests.has_key?(helper).should be_false
        end
      end
    end
  end
end

if can_split_release_fixture?
  describe "#build" do
    it "counts a same-size method body edit with unchanged modification time as body-only" do
      with_tempfile("same_metadata_method_body") do |directory|
        Dir.mkdir_p(directory)
        program = File.join(directory, "program.cr")
        helper = File.join(directory, "helper.cr")
        output = File.join(directory, "program")
        source = "require \"./helper\"\nputs helper_number\n"
        File.write(program, source)
        File.write(helper, "def helper_number\n  12\nend\n")
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = 2
        compiler.incremental = true
        compiler.signature_tracking = true
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        Process.capture(output).should eq("12\n")
        stamp = File.info(helper).modification_time
        File.write(helper, "def helper_number\n  73\nend\n")
        File.touch(helper, stamp)
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        compiler.compilation_skipped?.should be_false
        Process.capture(output).should eq("73\n")
        compiler.@last_body_only_count.should eq(1)
        compiler.@last_structural_count.should eq(0)
      end
    end

    it "writes the executable and retains valid partition objects on an incremental rebuild" do
      with_tempfile("release_partition_build_reuse") do |directory|
        Dir.mkdir_p(directory)
        program = File.join(directory, "program.cr")
        File.write(program, PARTITION_RECORDS_PROGRAM)
        output = File.join(directory, "program")
        2.times do |index|
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.release_units = 2
          compiler.incremental = true
          compiler.debug = Crystal::Debug::None
          ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
          compiler.build(Crystal::Compiler::Source.new(program, PARTITION_RECORDS_PROGRAM), output)
          compiler.compilation_skipped?.should eq(index == 1)
          partition_record_count(directory).should eq(2)
          Process.capture(output).should eq(PARTITION_RECORDS_OUTPUT)
        end
      end
    end

    it "saves incremental signatures for the remaining files when a required file disappears after codegen" do
      with_tempfile("release_partition_signature_io") do |directory|
        Dir.mkdir_p(directory)
        program = File.join(directory, "program.cr")
        helper = File.join(directory, "helper.cr")
        source = "require \"./helper\"\n" + PARTITION_RECORDS_PROGRAM
        File.write(program, source)
        File.write(helper, "record Helper, value : UInt8\n")
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = 2
        compiler.incremental = true
        compiler.signature_tracking = true
        compiler.on_release_partition_plan = ->(_plan : LLVM::PartitionPlan) do
          File.delete(helper)
          nil
        end
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        output = File.join(directory, "program")
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        File.exists?(helper).should be_false
        data = Crystal::IncrementalCache.load(program_cache_directory(directory), Crystal::Config.version, compiler.codegen_target.to_s, compiler.flags, compiler.prelude)
        cache = data || raise "expected a saved incremental cache"
        signatures = cache.file_signatures || raise "expected signature tracking"
        signatures.should_not be_empty
        signatures.has_key?(helper).should be_false
        cache.file_fingerprints.has_key?(helper).should be_false
        cache.file_fingerprints.should be_empty
        Process.capture(output).should eq(PARTITION_RECORDS_OUTPUT)

        compiler.on_release_partition_plan = nil
        expect_raises(Crystal::CodeError, "can't find file './helper'") do
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
        end
        compiler.compilation_skipped?.should be_false

        File.write(helper, "puts 42\n")
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        compiler.compilation_skipped?.should be_false
        Process.capture(output).should eq("42\n" + PARTITION_RECORDS_OUTPUT)
        rebuilt = Crystal::IncrementalCache.load(program_cache_directory(directory), Crystal::Config.version, compiler.codegen_target.to_s, compiler.flags, compiler.prelude)
        refreshed = rebuilt || raise "expected the replacement dependency in the cache"
        refreshed.file_fingerprints.has_key?(File.realpath(helper)).should be_true
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        compiler.compilation_skipped?.should be_true

        FileUtils.rm_rf(program_cache_directory(directory))
        clean_output = File.join(directory, "clean")
        clean = Crystal::Compiler.new
        clean.release!
        clean.release_units = 2
        clean.no_cache = true
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| clean.flags.concat(flags.split) }
        clean.build(Crystal::Compiler::Source.new(program, source), clean_output)
        unit_with_partitions(clean).reused_partition_count.should eq(0)
        Process.capture(output).should eq(Process.capture(clean_output))
      end
    end

    it "rejects a fingerprint for a replacement restored between signature extraction and cache save" do
      with_tempfile("release_partition_signature_restore") do |directory|
        Dir.mkdir_p(directory)
        program = File.join(directory, "program.cr")
        helper = File.join(directory, "helper.cr")
        output = File.join(directory, "program")
        source = "require \"./helper\"\n" + PARTITION_RECORDS_PROGRAM
        File.write(program, source)
        File.write(helper, "puts 12\n")
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = 2
        compiler.release_module_bitcode = false
        compiler.incremental = true
        compiler.signature_tracking = true
        tracker = RestoreDependencyBeforeCacheSave.new(helper)
        compiler.progress_tracker = tracker
        compiler.on_release_partition_plan = ->(_plan : LLVM::PartitionPlan) do
          File.delete(helper)
          nil
        end
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        tracker.restored?.should be_true
        Process.capture(output).should eq("12\n" + PARTITION_RECORDS_OUTPUT)
        cache = Crystal::IncrementalCache.load(program_cache_directory(directory), Crystal::Config.version, compiler.codegen_target.to_s, compiler.flags, compiler.prelude)
        saved = cache || raise "expected incremental hints"
        saved.file_fingerprints.should be_empty
        compiler.on_release_partition_plan = nil
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        compiler.compilation_skipped?.should be_false
        Process.capture(output).should eq("73\n" + PARTITION_RECORDS_OUTPUT)
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        compiler.compilation_skipped?.should be_true
      end
    end

    {false, true}.each do |warm|
      it "rejects changed contents with identical file metadata between signatures and cache save (warm=#{warm})" do
        with_tempfile("signature_changed_#{warm}") do |directory|
          Dir.mkdir_p(directory)
          program = File.join(directory, "program.cr")
          helper = File.join(directory, "helper.cr")
          output = File.join(directory, "program")
          source = "require \"./helper\"\n" + PARTITION_RECORDS_PROGRAM
          File.write(program, source)
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.release_units = 2
          compiler.release_module_bitcode = false
          compiler.incremental = true
          compiler.signature_tracking = true
          ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
          if warm
            File.write(helper, "puts 1234\n")
            compiler.build(Crystal::Compiler::Source.new(program, source), output)
            Process.capture(output).should eq("1234\n" + PARTITION_RECORDS_OUTPUT)
          end

          File.write(helper, "puts 12\n")
          original_mtime = File.info(helper).modification_time.to_unix_ms
          tracker = RestoreDependencyBeforeCacheSave.new(helper, replace_existing: true)
          compiler.progress_tracker = tracker
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          tracker.restored?.should be_true
          File.info(helper).modification_time.to_unix_ms.should eq(original_mtime)
          Process.capture(output).should eq("12\n" + PARTITION_RECORDS_OUTPUT)
          cache = Crystal::IncrementalCache.load(program_cache_directory(directory), Crystal::Config.version, compiler.codegen_target.to_s, compiler.flags, compiler.prelude)
          saved = cache || raise "missing incremental hints"
          signatures = saved.file_signatures || raise "missing signatures"
          signatures.has_key?(File.realpath(helper)).should be_true
          saved.file_fingerprints.should be_empty
          saved.allocation_hints.should_not be_nil

          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          compiler.compilation_skipped?.should be_false
          Process.capture(output).should eq("73\n" + PARTITION_RECORDS_OUTPUT)
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          compiler.compilation_skipped?.should be_true

          stamp = File.info(helper).modification_time
          File.write(helper, "puts 99\n")
          File.touch(helper, stamp)
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          compiler.compilation_skipped?.should be_false
          Process.capture(output).should eq("99\n" + PARTITION_RECORDS_OUTPUT)
          # SignatureExtractor treats a top-level call as potentially
          # generating declarations, even for a change to a literal.
          compiler.@last_body_only_count.should eq(0)
          compiler.@last_structural_count.should eq(1)
        end
      end
    end

    {false, true}.each do |warm|
      it "rejects a post-codegen replacement before signature extraction (warm=#{warm})" do
        with_tempfile("changed_before_signatures_#{warm}") do |directory|
          Dir.mkdir_p(directory)
          program = File.join(directory, "program.cr")
          helper = File.join(directory, "helper.cr")
          output = File.join(directory, "program")
          source = "require \"./helper\"\n"
          File.write(program, source)
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.release_units = 2
          compiler.release_module_bitcode = false
          compiler.incremental = true
          compiler.signature_tracking = true
          ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
          if warm
            File.write(helper, "puts 1234\n")
            compiler.build(Crystal::Compiler::Source.new(program, source), output)
            Process.capture(output).should eq("1234\n")
          end
          File.write(helper, "puts 12\n")
          stamp = File.info(helper).modification_time
          compiler.on_release_partition_plan = ->(_plan : LLVM::PartitionPlan) do
            File.write(helper, "puts 73\n")
            File.touch(helper, stamp)
            nil
          end
          with_env("CRYSTAL_PARALLEL_PARSE": warm ? "0" : "1") do
            compiler.build(Crystal::Compiler::Source.new(program, source), output)
          end
          Process.capture(output).should eq("12\n")
          File.info(helper).modification_time.to_unix_ms.should eq(stamp.to_unix_ms)
          cache = Crystal::IncrementalCache.load(program_cache_directory(directory), Crystal::Config.version, compiler.codegen_target.to_s, compiler.flags, compiler.prelude)
          saved = cache || raise "expected saved hints"
          saved.file_fingerprints.should be_empty

          compiler.on_release_partition_plan = nil
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          compiler.compilation_skipped?.should be_false
          Process.capture(output).should eq("73\n")
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          compiler.compilation_skipped?.should be_true
          FileUtils.rm_rf(program_cache_directory(directory))
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          compiler.compilation_skipped?.should be_false
          unit_with_partitions(compiler).reused_partition_count.should eq(0)
          Process.capture(output).should eq("73\n")
        end
      end
    end

    {false, true}.each do |invalid_bytes|
      it "keeps the finished output and rejects a malformed dependency on the next build (invalid UTF-8=#{invalid_bytes})" do
        with_tempfile("malformed_after_codegen_#{invalid_bytes}") do |directory|
          Dir.mkdir_p(directory)
          program = File.join(directory, "program.cr")
          helper = File.join(directory, "helper.cr")
          output = File.join(directory, "program")
          source = "require \"./helper\"\n"
          File.write(program, source)
          File.write(helper, "puts 12\n")
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.release_units = 2
          compiler.incremental = true
          compiler.signature_tracking = true
          ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
          compiler.on_release_partition_plan = ->(_plan : LLVM::PartitionPlan) do
            if invalid_bytes
              File.write(helper, Bytes[0xff])
            else
              File.write(helper, "def unfinished(\n")
            end
            nil
          end
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          Process.capture(output).should eq("12\n")
          cache = Crystal::IncrementalCache.load(program_cache_directory(directory), Crystal::Config.version, compiler.codegen_target.to_s, compiler.flags, compiler.prelude)
          saved = cache || raise "missing incremental hints"
          saved.file_fingerprints.should be_empty
          saved.allocation_hints.should_not be_nil
          compiler.on_release_partition_plan = nil
          if invalid_bytes
            expect_raises(InvalidByteSequenceError, "malformed UTF-8") do
              compiler.build(Crystal::Compiler::Source.new(program, source), output)
            end
          else
            expect_raises(Crystal::CodeError, "while requiring") do
              compiler.build(Crystal::Compiler::Source.new(program, source), output)
            end
          end
          compiler.compilation_skipped?.should be_false
          File.write(helper, "puts 73\n")
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
          compiler.compilation_skipped?.should be_false
          Process.capture(output).should eq("73\n")
        end
      end
    end

    it "rejects a partially fingerprinted dependency set without signature tracking" do
      with_tempfile("missing_fingerprint") do |directory|
        Dir.mkdir_p(directory)
        program = File.join(directory, "program.cr")
        first = File.join(directory, "first.cr")
        last = File.join(directory, "last.cr")
        output = File.join(directory, "program")
        source = "require \"./first\"\nrequire \"./last\"\n"
        File.write(program, source)
        File.write(first, "puts 1\n")
        File.write(last, "puts 2\n")
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = 2
        compiler.release_module_bitcode = false
        compiler.incremental = true
        compiler.signature_tracking = false
        compiler.on_release_partition_plan = ->(_plan : LLVM::PartitionPlan) do
          File.delete(last)
          nil
        end
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        Process.capture(output).should eq("1\n2\n")
        cache = Crystal::IncrementalCache.load(program_cache_directory(directory), Crystal::Config.version, compiler.codegen_target.to_s, compiler.flags, compiler.prelude)
        saved = cache || raise "missing incremental hints"
        saved.file_signatures.should be_nil
        saved.file_fingerprints.should be_empty
        saved.allocation_hints.should_not be_nil
        compiler.on_release_partition_plan = nil
        expect_raises(Crystal::CodeError, "can't find file './last'") do
          compiler.build(Crystal::Compiler::Source.new(program, source), output)
        end
        File.write(last, "puts 3\n")
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        compiler.compilation_skipped?.should be_false
        Process.capture(output).should eq("1\n3\n")
        compiler.build(Crystal::Compiler::Source.new(program, source), output)
        compiler.compilation_skipped?.should be_true
      end
    end

    context "at the boundary of partitioning" do
      it "emits two release partitions at two units" do
        with_tempfile("release_partition_build_two") do |directory|
          Dir.mkdir_p(directory)
          program = File.join(directory, "program.cr")
          File.write(program, PARTITION_RECORDS_PROGRAM)
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.release_units = 2
          ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
          compiler.build(Crystal::Compiler::Source.new(program, PARTITION_RECORDS_PROGRAM), File.join(directory, "program"))
          unit_with_partitions(compiler).partition_count.should eq(2)
        end
      end
    end

    context "just past the boundary toward a single unit" do
      it "does not split a single release unit" do
        with_tempfile("release_partition_build_one") do |directory|
          Dir.mkdir_p(directory)
          program = File.join(directory, "program.cr")
          File.write(program, PARTITION_RECORDS_PROGRAM)
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.release_units = 1
          ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
          compiler.build(Crystal::Compiler::Source.new(program, PARTITION_RECORDS_PROGRAM), File.join(directory, "program"))
          partition_record_count(directory).should eq(0)
          cache_files_ending_with(directory, ".p0of1.o").should be_empty
        end
      end
    end
  end

  describe "#compile" do
    it "ignores a warmed partition cache under no-cache and writes reusable records" do
      with_tempfile("release_partition_ignore_records") do |directory|
        Dir.mkdir_p(directory)
        build_partitioned_program_with(directory, "warm") { }
        original = partition_objects(directory)
        reads = Atomic(UInt8).new(0_u8)
        emitted = Array(Bool).new(4, false)
        rebuilt = build_partitioned_program_with(directory, "forced") do |compiler|
          compiler.no_cache = true
          compiler.on_release_partition = ->(partition : TrackedPartition, stage : PartitionStage) do
            reads.add(1) if stage.reading_record?
            emitted[partition.index] = true if stage.emitting?
            nil
          end
        end
        reads.get.should eq(0)
        emitted.should eq([true, true, true, true])
        unit_with_partitions(rebuilt).reused_partition_count.should eq(0)
        partition_objects(directory).should eq(original)
        after = build_partitioned_program_with(directory, "after") { }
        unit_with_partitions(after).reused_partition_count.should eq(4)
        Process.capture(executable_of(directory, "after")).should eq(PARTITION_RECORDS_OUTPUT)
      end
    end

    it "runs the partition waves with either ambient whole-module setting" do
      with_tempfile("release_partition_ambient_cache") do |directory|
        Dir.mkdir_p(directory)
        build_partitioned_program_with(directory, "warm") { }
        {"0", "1"}.each do |setting|
          with_env("CRYSTAL_RELEASE_MODULE_BC": setting) do
            reuses = Atomic(UInt8).new(0_u8)
            result = build_partitioned_program_with(directory, "reuse_#{setting}") do |compiler|
              compiler.on_release_partition = ->(_partition : TrackedPartition, stage : PartitionStage) do
                reuses.add(1) if stage.reusing?
                nil
              end
            end
            result.release_module_bitcode?.should be_false
            reuses.get.should eq(4)
            whole_module_cache_files(directory).should be_empty
          end
        end
      end
    end

    context "at the boundary of a single worker" do
      it "finishes both partitions on the one available lane" do
        with_tempfile("release_partition_serial_finish") do |directory|
          Dir.mkdir_p(directory)
          finished = [] of UInt32
          result = build_partitioned_program_with(directory, "serial", release_units: 2, n_threads: 1) do |compiler|
            compiler.on_release_partition = ->(partition : TrackedPartition, stage : PartitionStage) do
              finished << partition.index.to_u32 if stage.finished?
              nil
            end
          end
          finished.should eq([0_u32, 1_u32])
          unit_with_partitions(result).partition_worker_count.should eq(1)
        end
      end
    end

    context "just past the boundary of an available output path" do
      it "propagates a failed object rename and leaves no reusable record for that partition" do
        with_tempfile("release_partition_failed_rename") do |directory|
          Dir.mkdir_p(directory)
          record = ""
          expect_raises(File::Error, "Error renaming file") do
            build_partitioned_program_with(directory, "blocked", release_units: 2, n_threads: 1) do |compiler|
              compiler.on_release_partition = ->(partition : TrackedPartition, stage : PartitionStage) do
                if stage.emitting? && partition.index == 0
                  record = partition.record_name
                  Dir.mkdir_p(partition.object_name)
                end
                nil
              end
            end
          end
          record.should_not be_empty
          File.exists?(record).should be_false
        end
      end
    end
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
            threads_pool.thread_count.should eq(3)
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
        Process.capture(executable_of(directory, "fibers")).should eq(PARTITION_RECORDS_OUTPUT)
      end
    end

    {% if !flag?(:without_mt) && Fiber.has_constant?(:ExecutionContext) %}
      describe Crystal::Compiler::ReleasePartitionThreadPool do
        it "compiles at the maximum cap, defaults to that cap, and rejects its successor before allocating a thread" do
          pool = Crystal::Compiler::ReleasePartitionThreadPool.new(64)
          begin
            Crystal::Compiler::ReleasePartitionThreadPool.new.maximum_thread_count.should eq(64_u8)
            pool.maximum_thread_count.should eq(64_u8)
            expect_raises(ArgumentError) { Crystal::Compiler::ReleasePartitionThreadPool.new(65) }.message.should eq("Release partition thread pool cap must be at least 1 and at most 64, got 65")
            expect_raises(ArgumentError) { Crystal::Compiler::ReleasePartitionThreadPool.new(Int32::MAX) }.message.should eq("Release partition thread pool cap must be at least 1 and at most 64, got 2147483647")
            pool.thread_count.should eq(0)
            with_tempfile("release_partition_maximum_cap") do |directory|
              Dir.mkdir_p(directory)
              result = build_partitioned_program_with(directory, "maximum", release_units: 2, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = pool
              end
              unit_with_partitions(result).partition_worker_count.should eq(2)
              pool.thread_count.should eq(1)
              pool.outstanding_job_count.should eq(0)
              Process.capture(executable_of(directory, "maximum")).should eq(PARTITION_RECORDS_OUTPUT)
            end
          ensure
            pool.close
          end
        end

        it "sizes threads by --threads and @partition_worker_count, reuses them across builds, keeps extra threads idle, and honors the pool cap" do
          with_tempfile("release_partition_pool_sizing") do |directory|
            Dir.mkdir_p(directory)
            pool = Crystal::Compiler::ReleasePartitionThreadPool.new(8)
            single_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(4)
            workers_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(4)
            capped_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(2)
            begin
              # Single worker (--threads 1): runs directly on the calling thread, starting 0 pool threads.
              FileUtils.rm_rf(program_cache_directory(directory))
              single_worker = build_partitioned_program_with(directory, "single_worker", release_units: 4, n_threads: 1, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = single_pool
              end
              unit_with_partitions(single_worker).partition_count.should eq(4)
              unit_with_partitions(single_worker).partition_worker_count.should eq(1)
              single_pool.thread_count.should eq(0)
              single_pool.outstanding_job_count.should eq(0)
              Process.capture(executable_of(directory, "single_worker")).should eq(PARTITION_RECORDS_OUTPUT)

              # Smallest partitioned count (2): lane 0 runs on the calling thread, starting 1 pool thread and reusing it.
              FileUtils.rm_rf(program_cache_directory(directory))
              two_first = build_partitioned_program_with(directory, "two_first", release_units: 2, n_threads: 8, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = pool
              end
              unit_with_partitions(two_first).partition_count.should eq(2)
              unit_with_partitions(two_first).partition_worker_count.should eq(2)
              pool.thread_count.should eq(1)
              pool.outstanding_job_count.should eq(0)
              Process.capture(executable_of(directory, "two_first")).should eq(PARTITION_RECORDS_OUTPUT)

              FileUtils.rm_rf(program_cache_directory(directory))
              build_partitioned_program_with(directory, "two_second", release_units: 2, n_threads: 8, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = pool
              end
              pool.thread_count.should eq(1)
              pool.outstanding_job_count.should eq(0)

              # Four partitions with --threads 2: stays at 1 pool thread (+ calling thread = 2), never 3.
              FileUtils.rm_rf(program_cache_directory(directory))
              four_on_two = build_partitioned_program_with(directory, "four_on_two", release_units: 4, n_threads: 2, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = pool
              end
              unit_with_partitions(four_on_two).partition_count.should eq(4)
              unit_with_partitions(four_on_two).partition_worker_count.should eq(2)
              pool.thread_count.should eq(1)
              objects_on_two = partition_objects(directory)
              Process.capture(executable_of(directory, "four_on_two")).should eq(PARTITION_RECORDS_OUTPUT)

              # Four partitions with --threads 8: grows pool from 1 to 3 (+ calling thread = 4) and matches objects.
              FileUtils.rm_rf(program_cache_directory(directory))
              four_on_eight = build_partitioned_program_with(directory, "four_on_eight", release_units: 4, n_threads: 8, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = pool
              end
              unit_with_partitions(four_on_eight).partition_worker_count.should eq(4)
              pool.thread_count.should eq(3)
              partition_objects(directory).should eq(objects_on_two)

              # A later build needing fewer workers reuses 1 pool thread while the extra 2 sit idle.
              FileUtils.rm_rf(program_cache_directory(directory))
              later_two = build_partitioned_program_with(directory, "later_two", release_units: 4, n_threads: 2, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = pool
              end
              unit_with_partitions(later_two).partition_worker_count.should eq(2)
              pool.thread_count.should eq(3)
              pool.outstanding_job_count.should eq(0)

              # --release-partition-workers also sizes the pool (2 workers = calling thread + 1 pool thread).
              FileUtils.rm_rf(program_cache_directory(directory))
              explicit_workers = build_partitioned_program_with(directory, "explicit_workers", release_units: 4, n_threads: 8, release_partition_workers: 2, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = workers_pool
              end
              unit_with_partitions(explicit_workers).partition_worker_count.should eq(2)
              workers_pool.thread_count.should eq(1)
              workers_pool.outstanding_job_count.should eq(0)

              # A pool cap of 2 bounds remote threads to 2 (+ calling thread = 3 concurrent workers).
              FileUtils.rm_rf(program_cache_directory(directory))
              capped = build_partitioned_program_with(directory, "capped", release_units: 4, n_threads: 8, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = capped_pool
              end
              unit_with_partitions(capped).partition_worker_count.should eq(3)
              capped_pool.thread_count.should eq(2)
              capped_pool.outstanding_job_count.should eq(0)
              partition_objects(directory).should eq(objects_on_two)

              # The shared process-wide pool reuses threads across two builds in one process.
              shared_pool = Crystal::Compiler::ReleasePartitionThreadPool.shared
              FileUtils.rm_rf(program_cache_directory(directory))
              build_partitioned_program_with(directory, "shared_first", release_units: 4, n_threads: 4, release_partition_fibers: false) { }
              shared_count_after_first = shared_pool.thread_count
              shared_count_after_first.should be >= 3
              shared_count_after_first.should be <= Crystal::Compiler::ReleasePartitionThreadPool::MAXIMUM_THREAD_COUNT

              FileUtils.rm_rf(program_cache_directory(directory))
              build_partitioned_program_with(directory, "shared_second", release_units: 4, n_threads: 4, release_partition_fibers: false) { }
              shared_pool.thread_count.should eq(shared_count_after_first)
              shared_pool.outstanding_job_count.should eq(0)
            ensure
              pool.close
              single_pool.close
              workers_pool.close
              capped_pool.close
            end
          end
        end

        it "allows a custom pool to make progress on the caller's single scheduler" do
          with_tempfile("partition_concurrent_context") do |directory|
            Dir.mkdir_p(directory)
            scheduler = Fiber::ExecutionContext::Concurrent.new("single scheduler")
            complete = Channel(Exception?).new(1)
            pool = Crystal::Compiler::ReleasePartitionThreadPool.new(1) do |label, body|
              scheduler.spawn(name: label, &body)
              nil
            end
            begin
              pool.isolated_workers?.should be_false
              Crystal::Compiler::ReleasePartitionThreadPool.shared.isolated_workers?.should be_true
              scheduler.spawn do
                begin
                  build_partitioned_program_with(directory, "single", release_units: 2, release_partition_fibers: false) do |compiler|
                    compiler.release_partition_thread_pool = pool
                  end
                  complete.send(nil)
                rescue ex
                  complete.send(ex)
                end
              end
              select
              when error = complete.receive
                raise error if error
              when timeout(90.seconds)
                fail "a native join blocked the only scheduler"
              end
              pool.outstanding_job_count.should eq(0)
              pool.thread_count.should eq(1)
              Process.capture(executable_of(directory, "single")).should eq(PARTITION_RECORDS_OUTPUT)
            ensure
              pool.close
            end
          end
        end

        it "leaves a delayed caller its own partition through emission and reuse" do
          with_tempfile("release_partition_delayed_caller") do |directory|
            Dir.mkdir_p(directory)
            pool = Crystal::Compiler::ReleasePartitionThreadPool.new(3)
            begin
              {"emitted", "reused"}.each do |label|
                cold_reads = Array(Bool).new(4, false)
                cached_before_prepare = Array(Bool).new(4, false)
                prepared = Array(UInt64).new(4, 0_u64)
                finished = Array(UInt64).new(4, 0_u64)
                # Hold the OS thread. A channel receive would let this test
                # itself move the caller to another scheduler after the join.
                remote_done = Thread::WaitGroup.new(3)
                locked = Thread::WaitGroup.new(1)
                release_lock = Thread::WaitGroup.new(1)
                contended = false
                caller = 0_u64
                result = build_partitioned_program_with(directory, label, release_partition_fibers: false) do |compiler|
                  compiler.release_partition_thread_pool = pool
                  compiler.on_return_free_malloc_memory = -> do
                    if Fiber::ExecutionContext.current.is_a?(Fiber::ExecutionContext::Isolated)
                      remote_done.done
                    end
                    nil
                  end
                  compiler.on_release_partition = ->(partition : TrackedPartition, stage : PartitionStage) do
                    case stage
                    when .reading_record?
                      cold_reads[partition.index] = partition.@context.nil? && partition.@llvm_mod.nil?
                      # Force the caller to suspend on the path that opens a
                      # cached record, before it owns any LLVM allocation.
                      sleep 1.millisecond if partition.index == 0 && label == "reused"
                    when .loaded?
                      cached_before_prepare[partition.index] = !partition.reusable_record.nil?
                      prepared[partition.index] = Thread.current.object_id
                    when .before_finish_dispatch?
                      # Hold the actual pool lock on a different OS thread.
                      # Release only after the first dispatch fails try_lock.
                      pool.on_dispatch_contention = -> do
                        pool.on_dispatch_contention = nil
                        contended = true
                        release_lock.done
                      end
                      Fiber::ExecutionContext::Isolated.new("registration contention") do
                        pool.@mutex.synchronize do
                          locked.done
                          release_lock.wait(30.seconds) { raise "dispatch never attempted to take the held lock" }
                        end
                      end
                      locked.wait(30.seconds) { raise "worker failed to take the registration lock" }
                    when .before_local_finish?
                      caller = Thread.current.object_id
                      # Every remote lane has finished its last chance to steal.
                      remote_done.wait(90.seconds) { raise "release workers did not finish" }
                    when .writing_record?
                      # Disposal has happened and record I/O can still move the caller.
                      finished[partition.index] = Thread.current.object_id
                    when .finished?
                      finished[partition.index] = Thread.current.object_id if partition.reused?
                    end
                    nil
                  end
                end
                unit_with_partitions(result).reused_partition_count.should eq(label == "emitted" ? 0 : 4)
                cold_reads.should eq([true, true, true, true])
                cached_before_prepare.should eq(Array(Bool).new(4, label == "reused"))
                contended.should be_true
                prepared.uniq.size.should eq(4)
                prepared.first.should eq(caller)
                finished.should eq(prepared)
                pool.outstanding_job_count.should eq(0)
              end
            ensure
              pool.close
            end
          end
        end

        it "returns freed C-allocator memory after pre-split, on each Wave 2 worker, and after partition disposal" do
          with_tempfile("release_partition_page_return") do |directory|
            Dir.mkdir_p(directory)
            pool = Crystal::Compiler::ReleasePartitionThreadPool.new(4)
            begin
              # 4 workers (calling thread + 3 pool threads): 1 post-split + 4 Wave 2 workers + 1 post-plan = 6 calls.
              total_calls = Atomic(UInt8).new(0_u8)
              isolated_calls = Atomic(UInt8).new(0_u8)
              FileUtils.rm_rf(program_cache_directory(directory))
              build_partitioned_program_with(directory, "page_return_mt", release_units: 4, n_threads: 4, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = pool
                compiler.on_return_free_malloc_memory = -> do
                  total_calls.add(1)
                  if Fiber::ExecutionContext.current.is_a?(Fiber::ExecutionContext::Isolated)
                    isolated_calls.add(1)
                  end
                  nil
                end
              end
              total_calls.get.should eq(6)
              isolated_calls.get.should eq(3)

              # 1 worker (calling thread only): 1 post-split + 1 Wave 2 worker + 1 post-plan = 3 calls, 0 isolated.
              single_total = Atomic(UInt8).new(0_u8)
              single_isolated = Atomic(UInt8).new(0_u8)
              FileUtils.rm_rf(program_cache_directory(directory))
              build_partitioned_program_with(directory, "page_return_1w", release_units: 4, n_threads: 1, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = pool
                compiler.on_return_free_malloc_memory = -> do
                  single_total.add(1)
                  if Fiber::ExecutionContext.current.is_a?(Fiber::ExecutionContext::Isolated)
                    single_isolated.add(1)
                  end
                  nil
                end
              end
              single_total.get.should eq(3)
              single_isolated.get.should eq(0)
            ensure
              pool.close
            end
          end
        end

        it "does not inflate counters or wedge live workers when thread creation raises partway through a wave" do
          # Compiler level: starting the 3rd remote worker of a 4-partition build
          # raises; already-started Wave 1 workers drain cleanly before
          # plan/partition disposal, local_worker is skipped, and a subsequent
          # 3-worker build (calling thread + 2 surviving threads) reuses them.
          with_tempfile("release_partition_pool_partial_start_failure") do |directory|
            Dir.mkdir_p(directory)
            compiler_starts = 0_u8
            compiler_pool = Crystal::Compiler::ReleasePartitionThreadPool.new(4) do |name, body|
              compiler_starts += 1
              raise RuntimeError.new("simulated partition thread failure") if compiler_starts >= 3
              Fiber::ExecutionContext::Isolated.new(name, &body)
              nil
            end
            begin
              page_returns = Atomic(UInt8).new(0_u8)
              FileUtils.rm_rf(program_cache_directory(directory))
              expect_raises(RuntimeError, "simulated partition thread failure") do
                build_partitioned_program_with(directory, "failed", release_units: 4, n_threads: 4, release_partition_fibers: false) do |compiler|
                  compiler.release_partition_thread_pool = compiler_pool
                  compiler.on_return_free_malloc_memory = -> do
                    page_returns.add(1)
                    nil
                  end
                end
              end
              compiler_pool.thread_count.should eq(2)
              compiler_pool.outstanding_job_count.should eq(0)
              page_returns.get.should eq(2)

              FileUtils.rm_rf(program_cache_directory(directory))
              recovered = build_partitioned_program_with(directory, "recovered", release_units: 4, n_threads: 3, release_partition_fibers: false) do |compiler|
                compiler.release_partition_thread_pool = compiler_pool
              end
              unit_with_partitions(recovered).partition_worker_count.should eq(3)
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

    it "releases the plan after its last reader and disposes each context before writing, on reuse and on failed emission" do
      with_tempfile("release_partition_context_lifetime") do |directory|
        Dir.mkdir_p(directory)
        {"emit", "reuse", "fail"}.each do |label|
          FileUtils.rm_rf(program_cache_directory(directory)) if label == "fail"
          contexts = Array(LLVM::Context?).new(2, nil)
          stages = Array.new(2) { [] of PartitionStage }
          disposed = Array.new(2) { [] of Bool }
          plan_states = [] of Bool
          plans = [] of LLVM::PartitionPlan
          observe = ->(compiler : Crystal::Compiler) do
            compiler.on_release_partition_plan = ->(plan : LLVM::PartitionPlan) do
              plans << plan
              plan_states << plan.@disposed
              nil
            end
            compiler.on_release_partition = ->(partition : TrackedPartition, stage : PartitionStage) do
              index = partition.index
              plan = plans.first
              if stage.loaded?
                contexts[index] = partition.@context
                plan_states << plan.@disposed
              elsif stage.emitting? || stage.reusing?
                plan_states << plan.@disposed
              end
              unless stage.before_local_finish? || stage.before_finish_dispatch? || stage.reading_record?
                context = contexts[index] || raise "missing partition context"
                stages[index] << stage
                disposed[index] << disposed_partition?(partition, context)
                if stage.emitting? && label == "fail" && index == 0
                  # Force the real object rename to fail after LLVM emission.
                  Dir.mkdir_p(partition.object_name)
                end
              end
              nil
            end
            nil
          end

          if label == "fail"
            expect_raises(File::Error, "Error renaming file") do
              build_partitioned_program_with(directory, label, release_units: 2, n_threads: 1, &observe)
            end
            stages[0].should eq([PartitionStage::Loaded, PartitionStage::Emitting, PartitionStage::Finished, PartitionStage::Cleaned])
            disposed[0].should eq([false, false, true, true])
            disposed.each { |states| states.last.should be_true }
          else
            result = build_partitioned_program_with(directory, label, release_units: 2, n_threads: 1, &observe)
            unit_with_partitions(result).reused_partition_count.should eq(label == "emit" ? 0 : 2)
            2.times do |index|
              if label == "emit"
                stages[index].should eq([PartitionStage::Loaded, PartitionStage::Emitting, PartitionStage::WritingRecord, PartitionStage::Finished, PartitionStage::Cleaned])
                disposed[index].should eq([false, false, true, true, true])
              else
                stages[index].should eq([PartitionStage::Loaded, PartitionStage::Reusing, PartitionStage::Finished, PartitionStage::Cleaned])
                disposed[index].should eq([false, false, true, true])
              end
            end
            {% if flag?(:without_mt) %}
              plan_states.should eq([false, false, false, true, true])
            {% else %}
              plan_states.should eq([false, false, true, true, true])
            {% end %}
          end
        end
      end
    end

    {% unless flag?(:without_mt) %}
      {false, true}.each do |use_fibers|
        it "disposes the shared plan on the last of two controlled readers (fibers=#{use_fibers})" do
          with_tempfile("partition_two_readers_#{use_fibers}") do |directory|
            Dir.mkdir_p(directory)
            held = Channel(Nil).new(1)
            allow_last = Channel(Nil).new(1)
            plans = [] of LLVM::PartitionPlan
            live_after_first = false
            disposed_after_last = false
            result = build_partitioned_program_with(directory, "readers", release_units: 2, n_threads: 2, release_partition_fibers: use_fibers) do |compiler|
              compiler.on_release_partition_plan = ->(plan : LLVM::PartitionPlan) do
                plans << plan
                nil
              end
              compiler.on_release_partition = ->(partition : TrackedPartition, stage : PartitionStage) do
                if stage.reading_record?
                  if partition.index == 1
                    held.send(nil)
                    select
                    when allow_last.receive
                    when timeout(60.seconds)
                      raise "first partition did not finish reading"
                    end
                  else
                    select
                    when held.receive
                    when timeout(60.seconds)
                      raise "second reader never reached its barrier"
                    end
                  end
                elsif stage.loaded?
                  if partition.index == 0
                    live_after_first = !plans.first.@disposed
                    allow_last.send(nil)
                  else
                    disposed_after_last = plans.first.@disposed
                  end
                end
                nil
              end
            end
            unit_with_partitions(result).partition_worker_count.should eq(2)
            live_after_first.should be_true
            disposed_after_last.should be_true
            plans.first.@disposed.should be_true
            Process.capture(executable_of(directory, "readers")).should eq(PARTITION_RECORDS_OUTPUT)
          end
        end
      end

      it "finishes both waves when the fiber spawner runs each body inline" do
        with_tempfile("release_partition_inline") do |directory|
          Dir.mkdir_p(directory)
          completions = Channel(Exception?).new(1)
          launches = 0_u8
          ::spawn do
            begin
              build_partitioned_program_with(directory, "inline", release_units: 2, release_partition_fibers: true) do |compiler|
                compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) do
                  launches += 1
                  body.call
                end
              end
              completions.send(nil)
            rescue ex
              completions.send(ex)
            end
          end
          select
          when error = completions.receive
            raise error if error
          when timeout(90.seconds)
            fail "inline fiber failed to return from registration"
          end
          launches.should eq(2)
          partition_record_count(directory).should eq(2)
          Process.capture(executable_of(directory, "inline")).should eq(PARTITION_RECORDS_OUTPUT)
        end
      end

      it "releases every context and skips emission when preparation fails immediately after loading" do
        with_tempfile("release_partition_prepare_failed") do |directory|
          Dir.mkdir_p(directory)
          failure = RuntimeError.new("prepare failed after loading partition 1")
          {"threads", "fibers"}.each do |mode|
            FileUtils.rm_rf(program_cache_directory(directory))
            {% if Fiber.has_constant?(:ExecutionContext) %}
              pool = Crystal::Compiler::ReleasePartitionThreadPool.new(1)
            {% end %}
            contexts = Array(LLVM::Context?).new(2, nil)
            cleaned = Array(Bool).new(2, false)
            finished = Atomic(UInt8).new(0_u8)
            plan_seen = [] of LLVM::PartitionPlan
            observed = expect_raises(RuntimeError, "prepare failed after loading partition 1") do
              build_partitioned_program_with(directory, "failed_#{mode}", release_units: 2, release_partition_fibers: mode == "fibers") do |compiler|
                {% if Fiber.has_constant?(:ExecutionContext) %}
                  compiler.release_partition_thread_pool = pool
                {% end %}
                compiler.on_release_partition_plan = ->(plan : LLVM::PartitionPlan) do
                  plan_seen << plan
                  nil
                end
                compiler.on_release_partition = ->(partition : TrackedPartition, stage : PartitionStage) do
                  index = partition.index
                  if stage.loaded?
                    contexts[index] = partition.@context
                    raise failure if index == 1
                  elsif stage.finished?
                    finished.add(1)
                  elsif stage.cleaned?
                    context = contexts[index] || raise "missing loaded context"
                    cleaned[index] = disposed_partition?(partition, context)
                  end
                  nil
                end
              end
            end
            {% if Fiber.has_constant?(:ExecutionContext) %}
              pool.outstanding_job_count.should eq(0)
              pool.thread_count.should eq(mode == "threads" ? 1 : 0)
            {% end %}
            observed.should be(failure)
            plan_seen.first.@disposed.should be_true
            cleaned.should eq([true, true])
            finished.get.should eq(0)
            partition_record_count(directory).should eq(0)
            retry_label = "recovered_#{mode}"
            build_partitioned_program_with(directory, retry_label, release_units: 2, release_partition_fibers: mode == "fibers") do |compiler|
              {% if Fiber.has_constant?(:ExecutionContext) %}
                compiler.release_partition_thread_pool = pool
              {% end %}
            end
            partition_record_count(directory).should eq(2)
            Process.capture(executable_of(directory, retry_label)).should eq(PARTITION_RECORDS_OUTPUT)
            {% if Fiber.has_constant?(:ExecutionContext) %}
              pool.outstanding_job_count.should eq(0)
            {% end %}
          ensure
            {% if Fiber.has_constant?(:ExecutionContext) %}
              pool.try &.close
            {% end %}
          end
        end
      end

      it "joins a partially emitted second wave before disposing abandoned partitions and recovers" do
        with_tempfile("release_partition_finish_abort") do |directory|
          Dir.mkdir_p(directory)
          launches = 0_u8
          contexts = Array(LLVM::Context?).new(4, nil)
          cleaned = Array(Bool).new(4, false)
          finished = Array(Bool).new(4, false)
          cleanup_saw_completion = false
          first_finish = [] of TrackedPartition
          attempt = ->(fail_rename : Bool) do
            launches = 0_u8
            emitted = Channel(Bool).new(1)
            release = Channel(Nil).new(1)
            first_finish.clear
            build_partitioned_program_with(directory, "aborted", release_partition_fibers: true) do |compiler|
              compiler.release_partition_fiber_spawner = ->(body : Proc(Nil)) do
                launches += 1
                if launches == 4
                  # Wake registration even when the worker fails before it
                  # reaches the record write (for example during object rename).
                  ::spawn do
                    body.call
                  ensure
                    emitted.close
                  end
                elsif launches == 5
                  begin
                    select
                    when ready = emitted.receive?
                      unless ready
                        raise first_finish.first.failure || RuntimeError.new("first finish worker exited before record writing")
                      end
                    when timeout(90.seconds)
                      raise "first finish worker did not reach record writing"
                    end
                    raise RuntimeError.new("simulated second wave launch failure")
                  ensure
                    release.close
                  end
                else
                  ::spawn(&body)
                end
                nil
              end
              compiler.on_release_partition = ->(partition : TrackedPartition, stage : PartitionStage) do
                index = partition.index
                case stage
                when .loaded?
                  contexts[index] = partition.@context
                  first_finish << partition if index == 1
                when .emitting?
                  Dir.mkdir_p(partition.object_name) if fail_rename && index == 1
                when .writing_record?
                  if index == 1
                    emitted.send(true)
                    release.receive?
                  end
                when .finished?
                  finished[index] = true
                when .cleaned?
                  context = contexts[index] || raise "partition was never loaded"
                  cleaned[index] = disposed_partition?(partition, context)
                  cleanup_saw_completion = finished[1] if index == 0
                end
                nil
              end
            end
          end
          expect_raises(RuntimeError, "simulated second wave launch failure") { attempt.call(false) }
          launches.should eq(5)
          cleanup_saw_completion.should be_true
          finished.should eq([false, true, false, false])
          cleaned.should eq([true, true, true, true])
          partition_record_count(directory).should eq(1)
          recovered = build_partitioned_program_with(directory, "recovered", release_partition_fibers: true) { }
          unit_with_partitions(recovered).reused_partition_count.should eq(1)
          partition_record_count(directory).should eq(4)
          Process.capture(executable_of(directory, "recovered")).should eq(PARTITION_RECORDS_OUTPUT)

          FileUtils.rm_rf(program_cache_directory(directory))
          cleaned.fill(false)
          finished.fill(false)
          cleanup_saw_completion = false
          failure = expect_raises(File::Error, "Error renaming file") { attempt.call(true) }
          failure.should be(first_finish.first.failure)
          launches.should eq(5)
          finished.should eq([false, true, false, false])
          cleaned.should eq([true, true, true, true])
          cleanup_saw_completion.should be_true
          partition_record_count(directory).should eq(0)
          FileUtils.rm_rf(program_cache_directory(directory))
          build_partitioned_program_with(directory, "retry_rename", release_partition_fibers: true) { }
          Process.capture(executable_of(directory, "retry_rename")).should eq(PARTITION_RECORDS_OUTPUT)
        end
      end

      it "rolls back the wait group and waits for started fibers when fiber creation raises partway through a wave" do
        # Compiler level: starting the 3rd fiber of a 4-partition build raises;
        # already-started Wave 1 fibers finish before plan/partition disposal,
        # and a follow-up fibers build succeeds.
        with_tempfile("release_partition_fiber_partial_start_failure") do |directory|
          Dir.mkdir_p(directory)
          compiler_launches = 0_u8
          wrappers_done = WaitGroup.new(2)
          active_fibers = Atomic(UInt8).new(0_u8)
          started_fibers = Atomic(UInt8).new(0_u8)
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
                    wrappers_done.done
                  end
                end
                nil
              end
            end
          end
          started_fibers.get.should eq(2)
          wrappers_done.wait
          active_fibers.get.should eq(0)

          FileUtils.rm_rf(program_cache_directory(directory))
          recovered = build_partitioned_program_with(directory, "recovered_fibers", release_units: 4, n_threads: 4, release_partition_fibers: true) { }
          unit_with_partitions(recovered).partition_count.should eq(4)
          Process.capture(executable_of(directory, "recovered_fibers")).should eq(PARTITION_RECORDS_OUTPUT)
        end
      end
    {% end %}
  end
else
  describe "Compiler on a target without LLVM module splitting" do
    it "builds a single module and runs the program without scheduling a partition" do
      with_tempfile("release_partition_unsplit") do |directory|
        Dir.mkdir_p(directory)
        result = build_partitioned_program_with(directory, "unsplit", release_units: 2) do |compiler|
          compiler.on_release_partition_plan = ->(_plan : LLVM::PartitionPlan) : Nil { raise "unexpected split" }
        end
        unit_with_partitions(result).partition_count.should eq(0)
        partition_record_count(directory).should eq(0)
        Process.capture(executable_of(directory, "unsplit")).should eq(PARTITION_RECORDS_OUTPUT)
      end
    end
  end
end
