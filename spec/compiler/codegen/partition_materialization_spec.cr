require "../../spec_helper"

{% skip_file if LibLLVM::IS_LT_170 || !(flag?(:darwin) || (flag?(:linux) && !flag?(:android))) %}

# Only the fixture binds this observer. Each partition owns its two counters.
lib LibLLVMExt
  fun observe_partition_work = LLVMExtObservePartitionWork(plan : PartitionPlanRef,
                                                           callback : (Void*, UInt32, Bool ->), data : Void*)
end

class LLVM::PartitionPlan
  # Pause inside a real load, after validation and before using the native plan.
  property before_native_read : Proc(UInt32, UInt32)?

  # Observe the real return from LLVM, including the straight-through path
  # where there is no native write or hash event.
  property after_load : Proc(UInt32, Nil)?

  def load_part(index : UInt32, *, hashes : Bool = true) : {LLVM::Context, LLVM::Module, String?}
    loaded = previous_def
    if observe = @after_load
      observe.call(index)
    end
    loaded
  end

  private def checked_index(index : UInt32) : UInt32
    part_index = previous_def
    if observe = @before_native_read
      return observe.call(part_index)
    end
    part_index
  end
end

private class ObservedPartitionUnit < Crystal::Compiler::CompilationUnit
  getter writes : StaticArray(UInt8, 2) = StaticArray[0_u8, 0_u8]
  getter hashes : StaticArray(UInt8, 2) = StaticArray[0_u8, 0_u8]
  property before_native_read : Proc(UInt32, UInt32)?
  property before_prepare : Proc(UInt32, LLVM::Module, Nil)?
  @plan : LLVM::PartitionPlan?
  @split_at = StaticArray(Time::Instant?, 2).new(nil)
  @written_at = StaticArray(Time::Instant?, 2).new(nil)
  @ready_at = StaticArray(Time::Instant?, 2).new(nil)
  @read_before_prepare = StaticArray(Float64?, 2).new(nil)
  {% if flag?(:without_mt) %}
    @first_finish_before_second : Float64?
  {% end %}
  @hashed_at = StaticArray(Time::Instant?, 2).new(nil)
  @loaded_at = StaticArray(Time::Instant?, 2).new(nil)

  # The callbacks capture this unit, which retains the plan. Break that
  # cycle so the collector can reclaim the plan after the example.
  def detach_observers : Nil
    if plan = @plan
      plan.before_native_read = nil
      plan.after_load = nil
    end
    @before_native_read = nil
    @before_prepare = nil
  end

  def plan : LLVM::PartitionPlan
    @plan || raise "expected a partition plan"
  end

  private def create_partition_plan : LLVM::PartitionPlan
    plan = super
    @plan = plan
    plan.before_native_read = @before_native_read
    plan.after_load = ->(index : UInt32) {
      @loaded_at[index] = Time.instant
      nil
    }
    LibLLVMExt.observe_partition_work(plan, ->(data, index, hashed) {
      Box(ObservedPartitionUnit).unbox(data).record_work(index, hashed)
    }, Box.box(self))
    plan
  end

  def record_work(index : UInt32, hashed : Bool) : Nil
    if hashed
      @hashed_at[index] = Time.instant
      @hashes[index] += 1_u8
    else
      @written_at[index] = Time.instant
      @writes[index] += 1_u8
    end
  end

  # Compare timestamps recorded on each worker with the timings actually
  # exported in the summary. No sleep or machine-dependent threshold is needed.
  def assert_timing_order : Nil
    returned = Time.instant
    timings = summary.list_of_partition_timings
    timings.size.should eq(2)
    timings.each_with_index do |timing, index|
      start = @split_at[index] || fail "missing split time for part #{index}"
      loaded = @loaded_at[index] || fail "missing load time for part #{index}"
      if compiler.straight_through?
        @written_at[index].should be_nil
        @hashed_at[index].should be_nil
      else
        hashed = @hashed_at[index] || fail "missing hash time for part #{index}"
        written = @written_at[index] || fail "missing serialization time for part #{index}"
        written.should be >= start
        hashed.should be >= written
        loaded.should be >= hashed
        timing.read_seconds.should be >= (written - start).total_seconds
        timing.read_seconds.should be >= (hashed - start).total_seconds
      end
      timing.read_seconds.should be >= (loaded - start).total_seconds
      timing.read_seconds.should eq(@read_before_prepare[index])
      ready = @ready_at[index] || fail "missing object for part #{index}"
      timing.finished_seconds.should be >= (ready - start).total_seconds
      timing.finished_seconds.should be <= (returned - start).total_seconds
      {% if flag?(:without_mt) %}
        if index == 0
          captured = @first_finish_before_second || fail "missing transition to the second emission"
          timing.finished_seconds.should eq(captured)
        end
      {% end %}
    end
  end

  private def prepare_partition(partition : ReleasePartition) : Nil
    @split_at[partition.index] = partition.started_at
    @read_before_prepare[partition.index] = partition.read_seconds
    partition.read_seconds.should be <= (Time.instant - partition.started_at).total_seconds
    partition.finished_seconds.should eq(0.0)
    if observe = @before_prepare
      observe.call(partition.index, partition.llvm_mod)
    end
    super
  end

  # The test directory starts empty. Observe the file transition across
  # the real optimizer, emitter and optional record writer.
  private def finish_partition(partition : ReleasePartition, list_of_partitions : Array(ReleasePartition)) : Nil
    partition.finished_seconds.should eq(0.0)
    {% if flag?(:without_mt) %}
      # A serial builder must publish part zero's time before starting part
      # one. Stamping both at the end charges the second emission twice.
      if partition.index == 1_u32
        entered = Time.instant
        first = list_of_partitions[0]
        first.index.should eq(0_u32)
        ready = @ready_at[0] || fail "first object missing at second emission"
        first.finished_seconds.should be >= (ready - first.started_at).total_seconds
        first.finished_seconds.should be <= (entered - first.started_at).total_seconds
        @first_finish_before_second = first.finished_seconds
      end
    {% end %}
    File.exists?(partition.object_name).should be_false
    super
    File.size(partition.object_name).should be > 0
    File.exists?(partition.record_name).should eq(!compiler.straight_through?)
    @ready_at[partition.index] = Time.instant
    partition.finished_seconds.should eq(0.0)
  end
end

private def assert_released(plan : LLVM::PartitionPlan) : Nil
  expect_raises(LLVM::PartitionPlan::Error, "BUG: release partition plan was disposed") { plan.bitcode_bytesize }
end

private def wait_for_reader(signal : Channel(Nil)) : Nil
  select
  when signal.receive
  when timeout(5.seconds)
    fail "partition reader did not reach the expected transition"
  end
end

# Two equal clusters give one definition to each part. An empty module
# cannot produce a plan, even with two partitions requested.
private def with_partition_unit(*, empty : Bool = false, straight_through : Bool = false, &)
  with_tempfile("partition_unit") do |directory|
    Dir.mkdir_p(directory)
    compiler = Crystal::Compiler.new
    compiler.release!
    compiler.straight_through = straight_through
    context = LLVM::Context.new
    begin
      path = File.join(directory, "unit.ll")
      File.write(path, empty ? "" : "define i32 @a() { ret i32 1 }\ndefine i32 @b() { ret i32 2 }\n")
      mod = context.parse_ir(LLVM::MemoryBuffer.from_file(path))
      compiler.release_partition_workers = 2
      unit = ObservedPartitionUnit.new(compiler, "unit", mod, directory, true, 2)
      begin
        yield unit
      ensure
        unit.detach_observers
      end
    ensure
      context.dispose
    end
  end
end

describe Crystal::Compiler::CompilationUnit do
  describe "#compile" do
    it "emits both objects from a two-part module" do
      with_partition_unit do |unit|
        unit.compile
        unit.object_names.size.should eq(2)
        unit.object_names.each { |path| File.size(path).should be > 0 }
      end
    end

    it "releases the plan before preparing the last reader and keeps both modules usable" do
      completed = with_partition_unit do |unit|
        entered = Channel(Nil).new(1)
        resume = Channel(Nil).new(1)
        released = Channel(Nil).new(1)
        reads = StaticArray[false, false]
        prepared = StaticArray[false, false]
        unit.before_native_read = ->(index : UInt32) {
          unit.plan.bitcode_bytesize.should be > 0
          reads[index] = true
          {% unless flag?(:without_mt) %}
            if index == 1
              entered.send(nil)
              wait_for_reader(resume)
              unit.plan.bitcode_bytesize.should be > 0
            else
              wait_for_reader(entered)
            end
          {% end %}
          index
        }
        unit.before_prepare = ->(index : UInt32, mod : LLVM::Module) {
          {% unless flag?(:without_mt) %}
            if index == 0
              # Part one is still inside load_part. Part zero has left its ensure.
              unit.plan.bitcode_bytesize.should be > 0
              resume.send(nil)
              wait_for_reader(released)
            else
              released.send(nil)
            end
          {% end %}
          assert_released(unit.plan)
          mod.to_s.should contain(index == 0 ? "define i32 @a(" : "define i32 @b(")
          prepared[index] = true
          nil
        }
        unit.compile
        reads.should eq(StaticArray[true, true])
        prepared.should eq(StaticArray[true, true])
        assert_released(unit.plan)
        unit.object_names.each { |path| File.size(path).should be > 0 }
        unit
      end
      completed.plan.before_native_read.should be_nil
      completed.plan.after_load.should be_nil
      completed.before_native_read.should be_nil
      completed.before_prepare.should be_nil
    end

    it "counts a failed native read and releases the plan without emitting a partial result" do
      completed = with_partition_unit do |unit|
        unit.compiler.release_partition_workers = 1
        first = true
        unit.before_native_read = ->(index : UInt32) {
          unit.plan.bitcode_bytesize.should be > 0
          if first
            first = false
            2_u32
          else
            index
          end
        }
        prepared = false
        unit.before_prepare = ->(index : UInt32, mod : LLVM::Module) {
          assert_released(unit.plan)
          mod.to_s.should contain(index == 0 ? "define i32 @a(" : "define i32 @b(")
          prepared = true
          nil
        }
        expect_raises(LLVM::PartitionPlan::Error, "failed to read release partition 2: no such release partition") { unit.compile }
        prepared.should eq({{ !flag?(:without_mt) }})
        assert_released(unit.plan)
        unit.object_names.each { |path| File.exists?(path).should be_false }
        unit
      end
      completed.plan.before_native_read.should be_nil
      completed.plan.after_load.should be_nil
      completed.before_native_read.should be_nil
      completed.before_prepare.should be_nil
    end

    context "at the boundary" do
      it "produces identical objects with and without hashes at the minimum split" do
        expected = with_partition_unit do |unit|
          unit.compile
          unit.writes.should eq(StaticArray[1_u8, 1_u8])
          unit.hashes.should eq(StaticArray[1_u8, 1_u8])
          unit.object_names.map { |path| File.read(path) }
        end
        with_partition_unit(straight_through: true) do |unit|
          unit.compile
          unit.writes.should eq(StaticArray[0_u8, 0_u8])
          unit.hashes.should eq(StaticArray[0_u8, 0_u8])
          unit.object_names.map { |path| File.read(path) }.should eq(expected)
        end
      end
    end

    context "just past the boundary" do
      it "rejects a module without any definitions" do
        with_partition_unit(empty: true) do |unit|
          expect_raises(Exception, "BUG: --release-units split a module that LLVM cannot split") { unit.compile }
        end
      end
    end
  end

  describe "#summary" do
    it "reports no bytes or timings before a plan exists" do
      with_partition_unit do |unit|
        summary = unit.summary
        summary.partition_bitcode_bytesize.should eq(0_i64)
        summary.partition_count.should eq(0)
        summary.list_of_partition_timings.should be_empty
      end
    end

    context "at the boundary" do
      it "still writes and hashes both parts with --no-cache" do
        with_partition_unit do |unit|
          unit.compiler.no_cache = true
          unit.compiler.straight_through?.should be_false
          unit.compile
          unit.writes.should eq(StaticArray[1_u8, 1_u8])
          unit.hashes.should eq(StaticArray[1_u8, 1_u8])
          unit.assert_timing_order
        end
      end

      it "reports the cached read after serialization and hashing and completion after the object and record exist" do
        with_partition_unit do |unit|
          unit.before_prepare = ->(_index : UInt32, _mod : LLVM::Module) {
            pending = unit.summary
            pending.partition_bitcode_bytesize.should be > 0
            pending.partition_count.should eq(0)
            pending.list_of_partition_timings.should be_empty
            nil
          }
          unit.compile
          unit.summary.partition_count.should eq(2)
          unit.summary.partition_bitcode_bytesize.should be > 0
          unit.assert_timing_order
        end
      end

      it "reports the straight-through read after loading and completion after the object exists" do
        with_partition_unit(straight_through: true) do |unit|
          unit.compile
          unit.summary.partition_count.should eq(2)
          unit.assert_timing_order
        end
      end
    end

    context "just past the boundary" do
      it "publishes no partial timings after the first missing partition" do
        with_partition_unit do |unit|
          unit.before_native_read = ->(_index : UInt32) { 2_u32 }
          expect_raises(LLVM::PartitionPlan::Error, "failed to read release partition 2: no such release partition") { unit.compile }
          unit.summary.partition_count.should eq(0)
          unit.summary.list_of_partition_timings.should be_empty
          assert_released(unit.plan)
        end
      end
    end
  end

  describe "#emit" do
    it "emits a single fresh object for an explicit output path" do
      with_partition_unit do |unit|
        output = "#{unit.object_name}-explicit"
        unit.emit(Crystal::Compiler::EmitTarget::OBJ, output, from_cache: false)
        File.size("#{output}#{unit.object_extension}").should be > 0
        unit.object_names.each { |path| File.exists?(path).should be_false }
      end
    end

    context "at the boundary" do
      it "materializes both parts when the requested object is the unit's own" do
        with_partition_unit do |unit|
          unit.emit(Crystal::Compiler::EmitTarget::OBJ, unit.object_name.rchop(unit.object_extension), from_cache: false)
          unit.object_names.size.should eq(2)
          unit.object_names.each { |path| File.size(path).should be > 0 }
        end
      end
    end

    context "just past the boundary" do
      it "reports an unsplittable module as an output error" do
        with_partition_unit(empty: true) do |unit|
          expect_raises(Crystal::CompilerError, "Could not write output file '#{unit.object_name}': BUG: --release-units split a module that LLVM cannot split") do
            unit.emit(Crystal::Compiler::EmitTarget::OBJ, unit.object_name.rchop(unit.object_extension), from_cache: false)
          end
        end
      end
    end
  end
end
