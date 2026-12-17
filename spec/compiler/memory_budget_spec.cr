require "../spec_helper"
require "../support/env"
require "../support/gc_tuning_state"

# Writes each `path => text` of *files* under *root*.
private def write_cgroup_files(root : String, files : Hash(String, String)) : Nil
  files.each do |path, text|
    full_path = File.join(root, path)
    Dir.mkdir_p(File.dirname(full_path))
    File.write(full_path, "#{text}\n")
  end
end

private GIBIBYTE = 1024_i64 ** 3
private PHYSICAL = 16_i64 * GIBIBYTE

# Reopen the same method a downstream compiler replaces. The override is
# scoped to each example by with_env and exists only in the spec binary.
struct Crystal::MemoryBudget
  def self.default_ceiling_target_bytes : UInt64
    if bytes = ENV["CRYSTAL_SPEC_CEILING_TARGET"]?
      return bytes.to_u64
    end
    previous_def
  end
end

describe Crystal::MemoryBudget do
  around_each do |example|
    with_gc_tuning_state_restored { example.run }
  end

  it "reads sizes in gigabytes, megabytes and plain megabytes" do
    Crystal::MemoryBudget.parse("4G").bytes.should eq(4_i64 * 1024 ** 3)
    Crystal::MemoryBudget.parse("4096M").bytes.should eq(4_i64 * 1024 ** 3)
    Crystal::MemoryBudget.parse("2048").bytes.should eq(2_i64 * 1024 ** 3)
    Crystal::MemoryBudget.parse("1.5g").bytes.should eq(1536_i64 * 1024 ** 2)
    Crystal::MemoryBudget.parse("3GB").bytes.should eq(3_i64 * 1024 ** 3)
  end

  it "rejects sizes it cannot read and sizes below 256 MB" do
    expect_raises(Crystal::Error, "Invalid memory budget: four") { Crystal::MemoryBudget.parse("four") }
    expect_raises(Crystal::Error, "too large") { Crystal::MemoryBudget.parse("99999999999G") }
    expect_raises(Crystal::Error, "too large") { Crystal::MemoryBudget.parse("9999999999999999999") }
    expect_raises(Crystal::Error, "at least 256M") { Crystal::MemoryBudget.parse("100M") }
  end

  it "lowers the IR kept in memory and the object stage's budget, never raises them" do
    compiler = Crystal::Compiler.new
    budget = Crystal::MemoryBudget.parse("2G")
    budget.resident_ir_megabytes.should eq(64)
    budget.object_stage_bytes.should eq(2_i64 * 1024 ** 3 - 256_i64 * 1024 ** 2)

    budget.apply(compiler)
    compiler.memory_budget.should eq(budget)
    compiler.resident_ir_megabytes.should eq(64)
    compiler.codegen_worker_memory_budget_bytes.should eq(budget.object_stage_bytes)

    compiler = Crystal::Compiler.new
    compiler.resident_ir_megabytes = 32
    compiler.codegen_worker_memory_budget_bytes = 512_i64 * 1024 ** 2
    budget.apply(compiler)
    compiler.resident_ir_megabytes.should eq(32)
    compiler.codegen_worker_memory_budget_bytes.should eq(512_i64 * 1024 ** 2)
  end

  it "runs as many release partitions at a time as fit in the budget, spills when needed, and refuses below one partition" do
    megabyte = 1024_i64 * 1024
    compiler = Crystal::Compiler.new
    compiler.n_threads = 8
    compiler.memory_budget = Crystal::MemoryBudget.parse("64G")
    compiler.release_partition_worker_count(8, (8 * megabyte).to_u64, (1024 * megabyte).to_u64).should eq(8)

    # The thread limit bounds how many run at once, whatever fits in memory.
    compiler.n_threads = 3
    compiler.release_partition_worker_count(8, (8 * megabyte).to_u64, (1024 * megabyte).to_u64).should eq(3)
    compiler.release_partition_worker_count(2, (8 * megabyte).to_u64, (1024 * megabyte).to_u64).should eq(2)
    compiler.n_threads = 8

    # 8 partitions of 2 MB of bitcode each: all of them held in memory, and 3 at work.
    held = 8 * 2 * Crystal::Compiler::RELEASE_PARTITION_HELD_BYTES_PER_BITCODE_BYTE
    working = 16 + 2 * Crystal::Compiler::RELEASE_PARTITION_WORKING_BYTES_PER_BITCODE_BYTE
    compiler.memory_budget = Crystal::MemoryBudget.new((1024 + held + 3 * working) * megabyte)
    schedule = compiler.release_partition_schedule(8, (16 * megabyte).to_u64, (1024 * megabyte).to_u64)
    schedule.worker_count.should eq(3)
    schedule.spills_optimized_bitcode?.should be_false
    compiler.release_partition_worker_count(8, (16 * megabyte).to_u64, (1024 * megabyte).to_u64).should eq(3)

    # Boundary between holding all 8 modules in memory and spilling Wave-1 bitcode:
    footprint_bytes = 512 * megabyte
    bitcode_bytes = 16 * megabyte
    held_bytes = held * megabyte
    working_bytes = working * megabyte
    spilled_worker_bytes = working_bytes + 2 * megabyte * Crystal::Compiler::RELEASE_PARTITION_HELD_BYTES_PER_BITCODE_BYTE
    in_memory_edge = footprint_bytes + held_bytes + working_bytes

    compiler.memory_budget = Crystal::MemoryBudget.new(in_memory_edge)
    compiler.release_partitions_fit_in_memory?(8, bitcode_bytes.to_u64, footprint_bytes.to_u64).should be_true
    at_in_memory = compiler.release_partition_schedule(8, bitcode_bytes.to_u64, footprint_bytes.to_u64)
    at_in_memory.worker_count.should eq(1)
    at_in_memory.spills_optimized_bitcode?.should be_false

    compiler.memory_budget = Crystal::MemoryBudget.new(in_memory_edge - 1)
    compiler.release_partitions_fit_in_memory?(8, bitcode_bytes.to_u64, footprint_bytes.to_u64).should be_false
    below_in_memory = compiler.release_partition_schedule(8, bitcode_bytes.to_u64, footprint_bytes.to_u64)
    below_in_memory.spills_optimized_bitcode?.should be_true
    expected_multi_room = (in_memory_edge - 1) - ((in_memory_edge - 1) // Crystal::Compiler::RELEASE_PARTITION_MULTI_WORKER_RESERVE_DIVISOR) - footprint_bytes
    below_in_memory.worker_count.should eq((expected_multi_room // spilled_worker_bytes).to_i32)

    # Boundary for 2 spilled workers vs 1 spilled worker (with ceiling skew reserve):
    # Find exact limit L where L - L // divisor >= footprint_bytes + 2 * spilled_worker_bytes,
    # while (L - 1) - (L - 1) // divisor < footprint_bytes + 2 * spilled_worker_bytes.
    divisor = Crystal::Compiler::RELEASE_PARTITION_MULTI_WORKER_RESERVE_DIVISOR
    required_after_reserve = footprint_bytes + 2_i64 * spilled_worker_bytes
    two_spilled_edge = (required_after_reserve // (divisor - 1_i64)) * divisor
    while two_spilled_edge - (two_spilled_edge // divisor) < required_after_reserve
      two_spilled_edge += 1_i64
    end
    while (two_spilled_edge - 1_i64) - ((two_spilled_edge - 1_i64) // divisor) >= required_after_reserve
      two_spilled_edge -= 1_i64
    end

    compiler.memory_budget = Crystal::MemoryBudget.new(two_spilled_edge - 1)
    compiler.release_partition_schedule(8, bitcode_bytes.to_u64, footprint_bytes.to_u64).should eq(
      Crystal::Compiler::ReleasePartitionSchedule.new(1, spills_optimized_bitcode: true)
    )
    compiler.memory_budget = Crystal::MemoryBudget.new(two_spilled_edge)
    compiler.release_partition_schedule(8, bitcode_bytes.to_u64, footprint_bytes.to_u64).should eq(
      Crystal::Compiler::ReleasePartitionSchedule.new(2, spills_optimized_bitcode: true)
    )
    compiler.memory_budget = Crystal::MemoryBudget.new(two_spilled_edge + 1)
    compiler.release_partition_schedule(8, bitcode_bytes.to_u64, footprint_bytes.to_u64).should eq(
      Crystal::Compiler::ReleasePartitionSchedule.new(2, spills_optimized_bitcode: true)
    )

    # Hard floor boundary: smallest possible partition set (1 partition at a time, spilled).
    minimum_edge = compiler.minimum_release_partition_ceiling_bytes(8, bitcode_bytes.to_u64, footprint_bytes.to_u64)
    minimum_edge.should eq(footprint_bytes + spilled_worker_bytes)

    # One step below the smallest possible partition set: refused with a clear
    # message for an explicit budget, while an implicit default ceiling falls
    # back to 1 spilled worker.
    compiler.memory_budget = Crystal::MemoryBudget.new(minimum_edge.to_i64 - 1)
    error = expect_raises(Crystal::CompilerError, "below the smallest possible release partition set") do
      compiler.release_partition_worker_count(8, bitcode_bytes.to_u64, footprint_bytes.to_u64)
    end
    error.message.to_s.should contain("512 MB already resident")
    error.message.to_s.should contain("#{spilled_worker_bytes // megabyte} MB for 1 partition")

    implicit_compiler = Crystal::Compiler.new
    implicit_compiler.n_threads = 8
    Crystal::MemoryBudget.new(minimum_edge.to_i64 - 1).apply(implicit_compiler, explicit: false)
    implicit_compiler.memory_budget_explicit?.should be_false
    implicit_schedule = implicit_compiler.release_partition_schedule(8, bitcode_bytes.to_u64, footprint_bytes.to_u64)
    implicit_schedule.worker_count.should eq(1)
    implicit_schedule.spills_optimized_bitcode?.should be_true

    # At the exact edge: accepted with 1 worker.
    compiler.memory_budget = Crystal::MemoryBudget.new(minimum_edge.to_i64)
    at_edge = compiler.release_partition_schedule(8, bitcode_bytes.to_u64, footprint_bytes.to_u64)
    at_edge.worker_count.should eq(1)
    at_edge.spills_optimized_bitcode?.should be_true

    # One step over the edge: accepted with 1 worker.
    compiler.memory_budget = Crystal::MemoryBudget.new(minimum_edge.to_i64 + 1)
    over_edge = compiler.release_partition_schedule(8, bitcode_bytes.to_u64, footprint_bytes.to_u64)
    over_edge.worker_count.should eq(1)
    over_edge.spills_optimized_bitcode?.should be_true

    # Explicit --release-partition-workers lowers concurrency without bypassing
    # the ceiling, including the automatic ceiling on a direct compiler.
    compiler.release_partition_workers = 3
    compiler.memory_budget = Crystal::MemoryBudget.parse("256M")
    expect_raises(Crystal::CompilerError, "below the smallest possible release partition set") do
      compiler.release_partition_worker_count(8, (1024 * megabyte).to_u64, (200 * megabyte).to_u64)
    end
    compiler.memory_budget = Crystal::MemoryBudget.new(two_spilled_edge)
    compiler.release_partition_worker_count(8, bitcode_bytes.to_u64, footprint_bytes.to_u64).should eq(2)
    compiler.memory_budget = nil
    compiler.release_partition_worker_count(8, (1024 * megabyte).to_u64, (200 * megabyte).to_u64).should eq(1)
    compiler.release_partition_worker_count(2, (1024 * megabyte).to_u64, (200 * megabyte).to_u64).should eq(1)
    compiler.release_partition_worker_count(8, 0_u64, 0_u64).should eq(3)
    compiler.release_partition_worker_count(2, 0_u64, 0_u64).should eq(2)
  end

  describe ".parse" do
    it "rounds fractional sizes down to whole bytes" do
      Crystal::MemoryBudget.parse("262144.0019K").bytes.should eq(268_435_457)
    end

    context "at the boundary" do
      it "accepts the last finite byte" do
        Crystal::MemoryBudget.parse("9007199254740991.998046875K").bytes.should eq(Int64::MAX - 1)
      end
    end

    context "just past the boundary" do
      it "keeps the unlimited sentinel reserved" do
        expect_raises(Crystal::Error, "Invalid memory budget: 9007199254740991.9990234375K (too large)") do
          Crystal::MemoryBudget.parse("9007199254740991.9990234375K")
        end
      end
    end
  end

  describe ".parse_ceiling" do
    it "accepts the largest whole KiB and the last finite byte, then refuses the reserved sentinel" do
      Crystal::MemoryBudget.parse_ceiling("9007199254740991K").bytes.should eq(Int64::MAX - 1023)
      Crystal::MemoryBudget.parse_ceiling("9007199254740991.998046875K").bytes.should eq(Int64::MAX - 1)
      ["9007199254740991.9990234375K", "9007199254740992K"].each do |size|
        message = "Invalid --memory-ceiling #{size.inspect}. Use none or a size of at least 256M (for example 8G)."
        expect_raises(Crystal::Error, message) { Crystal::MemoryBudget.parse_ceiling(size) }.message.should eq(message)
      end
    end

    it "parses binary units and the disabled value" do
      Crystal::MemoryBudget.parse_ceiling("8G").bytes.should eq(8_i64 * GIBIBYTE)
      Crystal::MemoryBudget.parse_ceiling("none").bytes.should eq(Int64::MAX)
    end

    context "at the boundary" do
      it "accepts 256 MiB" do
        Crystal::MemoryBudget.parse_ceiling("256M").bytes.should eq(Crystal::MemoryBudget::MINIMUM_BYTES)
      end
    end

    context "just past the boundary" do
      it "rejects smaller, empty, malformed and overflowing values" do
        ["262143K", "", "0", "-1", "unlimited", "8589934592G"].each do |size|
          expect_raises(Crystal::Error, "Invalid --memory-ceiling #{size.inspect}") do
            Crystal::MemoryBudget.parse_ceiling(size)
          end
        end
      end
    end
  end

  describe ".for_command" do
    it "replaces automatic sizing in either direction while retaining user and system bounds" do
      high = Crystal::MemoryBudget.parse_ceiling("8G")
      low = Crystal::MemoryBudget.parse_ceiling("1G")
      system = Crystal::MemoryBudget.parse("2G")
      Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil, ceiling: high).bytes.should eq(8_i64 * GIBIBYTE)
      Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil, ceiling: low).bytes.should eq(GIBIBYTE)
      Crystal::MemoryBudget.for_command(low, PHYSICAL.to_u64, system, ceiling: high).should eq(low)
      Crystal::MemoryBudget.for_command(high, PHYSICAL.to_u64, system, ceiling: high).should eq(system)
      Crystal::MemoryBudget.for_command(high, PHYSICAL.to_u64, nil, ceiling: low).should eq(low)
    end
    it "disables automatic scheduling with none while preserving independent limits" do
      disabled = Crystal::MemoryBudget.parse_ceiling("none")
      limit = Crystal::MemoryBudget.parse("2G")
      Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, limit, ceiling: disabled).should eq(limit)
      Crystal::MemoryBudget.for_command(limit, PHYSICAL.to_u64, nil, ceiling: disabled).should eq(limit)
      compiler = Crystal::Compiler.new
      compiler.n_threads = 8
      Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil, ceiling: disabled).apply(compiler)
      compiler.release_partition_worker_count(8, GIBIBYTE.to_u64, (4_i64 * GIBIBYTE).to_u64).should eq(8)
      compiler.codegen_worker_memory_budget_bytes.should be_nil
      Crystal::GCTuning.tight_heap_bytes.should eq(0)
    end

    context "at the boundary" do
      it "allows a requested budget flag to lower the ceiling, never raise it" do
        default_cap = Crystal::MemoryBudget::DEFAULT_CEILING_BYTES.to_i64
        Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil).bytes.should eq(default_cap)
        Crystal::MemoryBudget.for_command(Crystal::MemoryBudget.new(default_cap - 1), PHYSICAL.to_u64, nil).bytes.should eq(default_cap - 1)
        Crystal::MemoryBudget.for_command(Crystal::MemoryBudget.new(default_cap), PHYSICAL.to_u64, nil).bytes.should eq(default_cap)
        Crystal::MemoryBudget.for_command(Crystal::MemoryBudget.new(default_cap + 1), PHYSICAL.to_u64, nil).bytes.should eq(default_cap)
        Crystal::MemoryBudget.for_command(Crystal::MemoryBudget.parse("8G"), PHYSICAL.to_u64, nil).bytes.should eq(default_cap)
      end
    end

    context "just past the boundary" do
      it "refuses an extra byte above a system limit even with a raised ceiling" do
        limit = Crystal::MemoryBudget.new(GIBIBYTE)
        larger = Crystal::MemoryBudget.new(GIBIBYTE + 1)
        resolved = Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, limit, ceiling: larger)
        resolved.should_not eq(larger)
        resolved.should eq(limit)
      end
    end
  end

  describe ".default_ceiling_target_bytes" do
    it "uses the replacement for scheduling and the allocation floor, while the flag wins" do
      Crystal::MemoryBudget.default_ceiling_target_bytes.should eq(4_000_000_000_u64)
      with_env(CRYSTAL_SPEC_CEILING_TARGET: "6000000000") do
        budget = Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil)
        budget.bytes.should eq(6_000_000_000_i64)
        Crystal::MemoryBudget.default_ceiling_bytes(PHYSICAL.to_u64, nil).should eq(budget.bytes)
        Crystal::MemoryBudget.default_ceiling(4_u64 * GIBIBYTE.to_u64, nil).bytes.should eq(3_i64 * GIBIBYTE)
        compiler = Crystal::Compiler.new
        budget.apply(compiler, explicit: false)
        Crystal::GCTuning.keeps_front_end_floor_below_tight_heap?.should be_true
        Crystal::MemoryBudget.new(budget.bytes - 1).apply(compiler, explicit: false)
        Crystal::GCTuning.keeps_front_end_floor_below_tight_heap?.should be_false
        compiler.resident_ir_megabytes.should eq(178)

        {"3G", "8G", "none"}.each do |size|
          flag = Crystal::MemoryBudget.parse_ceiling(size)
          Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil, ceiling: flag).should eq(flag)
        end
      end
      Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil).bytes.should eq(4_000_000_000_i64)
    end

    context "at the boundary" do
      it "accepts the largest finite target with no RAM reading" do
        largest = Crystal::MemoryBudget::UNLIMITED_BYTES - 1
        with_env(CRYSTAL_SPEC_CEILING_TARGET: largest.to_s) do
          Crystal::MemoryBudget.default_ceiling(nil, nil).bytes.should eq(largest)
        end
      end
    end

    context "just past the boundary" do
      it "reserves the unlimited value for the explicit flag" do
        with_env(CRYSTAL_SPEC_CEILING_TARGET: Crystal::MemoryBudget::UNLIMITED_BYTES.to_s) do
          expect_raises(Crystal::Error, "Default memory ceiling must be below") do
            Crystal::MemoryBudget.default_ceiling(nil, nil)
          end
          flag = Crystal::MemoryBudget.parse_ceiling("8G")
          Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil, ceiling: flag).should eq(flag)
        end
      end
    end
  end

  describe ".default_ceiling" do
    it "caps the default ceiling at min(4 GB, 3/4 of physical RAM, system limit)" do
      default_cap = Crystal::MemoryBudget::DEFAULT_CEILING_BYTES.to_i64
      # Smallest physical memory whose 3/4 share reaches default_cap:
      # (physical // 4) * 3 >= 4_000_000_000  =>  physical // 4 >= 1_333_333_334.
      min_quarter_for_cap = (default_cap.to_u64 + Crystal::MemoryBudget::PHYSICAL_MEMORY_NUMERATOR - 1) // Crystal::MemoryBudget::PHYSICAL_MEMORY_NUMERATOR
      threshold_physical = min_quarter_for_cap * Crystal::MemoryBudget::PHYSICAL_MEMORY_DENOMINATOR

      Crystal::MemoryBudget.default_ceiling(PHYSICAL.to_u64, nil).bytes.should eq(default_cap)
      Crystal::MemoryBudget.default_ceiling(threshold_physical, nil).bytes.should eq(default_cap)
      Crystal::MemoryBudget.default_ceiling(threshold_physical - 4, nil).bytes.should eq((min_quarter_for_cap - 1) * 3)

      smaller_physical = 4_u64 * GIBIBYTE.to_u64
      expected_share = (smaller_physical // 4) * 3
      Crystal::MemoryBudget.default_ceiling(smaller_physical, nil).bytes.should eq(expected_share)

      container_limit = Crystal::MemoryBudget.new(2_i64 * GIBIBYTE)
      Crystal::MemoryBudget.default_ceiling(PHYSICAL.to_u64, container_limit).bytes.should eq(2_i64 * GIBIBYTE)
    end

    context "at the boundary" do
      it "preserves the exact minimum" do
        limit = Crystal::MemoryBudget.new(Crystal::MemoryBudget::MINIMUM_BYTES)
        Crystal::MemoryBudget.default_ceiling(PHYSICAL.to_u64, limit).should eq(limit)
      end
    end

    context "just past the boundary" do
      it "rejects a system budget one byte too small" do
        limit = Crystal::MemoryBudget.new(Crystal::MemoryBudget::MINIMUM_BYTES - 1)
        Crystal::MemoryBudget.default_ceiling(PHYSICAL.to_u64, limit).should_not eq(limit)
      end
    end
  end

  describe ".physical_memory_reading" do
    it "normalizes the signed OS reading only at the probe boundary" do
      Crystal::MemoryBudget.physical_memory_reading(1_i64).should eq(1_u64)
      Crystal::MemoryBudget.physical_memory_reading(nil).should be_nil
    end

    context "at the boundary" do
      it "accepts the largest signed OS reading and the full unsigned policy domain" do
        Crystal::MemoryBudget.physical_memory_reading(Int64::MAX).should eq(Int64::MAX.to_u64)
        Crystal::MemoryBudget.default_ceiling_bytes(UInt64::MAX, nil).should eq(4_000_000_000_u64)
      end
    end

    context "just past the boundary" do
      it "discards nonpositive readings" do
        Crystal::MemoryBudget.physical_memory_reading(0_i64).should be_nil
        Crystal::MemoryBudget.physical_memory_reading(-1_i64).should be_nil
        Crystal::MemoryBudget.physical_memory_reading(-1_i64).should_not eq(UInt64::MAX)
      end
    end
  end

  describe ".default_ceiling_bytes" do
    it "uses the decimal cap when the RAM reading is missing or unusable" do
      [nil, 0_i64, -1_i64].each do |reading|
        physical = Crystal::MemoryBudget.physical_memory_reading(reading)
        physical.should be_nil
        Crystal::MemoryBudget.default_ceiling(physical, nil).bytes.should eq(4_000_000_000_i64)
        Crystal::MemoryBudget.default_ceiling_bytes(physical, nil).should eq(4_000_000_000_i64)
      end
    end

    context "at the boundary" do
      it "floors both byte and budget results for small system and physical limits" do
        minimum = Crystal::MemoryBudget::MINIMUM_BYTES
        [minimum - 1, minimum, minimum + 1].each do |limit|
          system = Crystal::MemoryBudget.new(limit)
          expected = Math.max(limit, minimum)
          Crystal::MemoryBudget.default_ceiling_bytes(PHYSICAL.to_u64, system).should eq(expected)
          Crystal::MemoryBudget.default_ceiling(PHYSICAL.to_u64, system).bytes.should eq(expected)
        end
        physical = (minimum.to_u64 // 3) * 4
        Crystal::MemoryBudget.default_ceiling_bytes(physical, nil).should eq(minimum)
        Crystal::MemoryBudget.default_ceiling(physical, nil).bytes.should eq(minimum)
        Crystal::MemoryBudget.default_ceiling_bytes(physical + 4, nil).should eq(minimum + 2)
      end
    end

    context "just past the boundary" do
      it "discards zero physical memory without dropping a valid system cap" do
        limit = Crystal::MemoryBudget.new(GIBIBYTE)
        bytes = Crystal::MemoryBudget.default_ceiling_bytes(0_u64, limit)
        bytes.should_not eq(0)
        bytes.should eq(GIBIBYTE)
      end
    end
  end

  describe "#apply" do
    it "keeps the front-end allocation floor and default 256 MB resident-IR limit under the unflagged 4 GB default ceiling" do
      compiler = Crystal::Compiler.new
      Crystal::MemoryBudget.for_command(nil, PHYSICAL.to_u64, nil).apply(compiler, explicit: false)
      Crystal::GCTuning.keeps_front_end_floor_below_tight_heap?.should be_true
      compiler.resident_ir_megabytes.should eq(Crystal::Compiler::DEFAULT_RESIDENT_IR_MEGABYTES)

      explicit_compiler = Crystal::Compiler.new
      Crystal::MemoryBudget.parse("2G").apply(explicit_compiler, explicit: true)
      Crystal::GCTuning.keeps_front_end_floor_below_tight_heap?.should be_false
      explicit_compiler.resident_ir_megabytes.should eq(64)
    end

    context "at the boundary" do
      it "respects the exact resident IR allowance" do
        compiler = Crystal::Compiler.new
        budget = Crystal::MemoryBudget.new(Crystal::MemoryBudget::DEFAULT_CEILING_BYTES.to_i64)
        compiler.resident_ir_megabytes = budget.resident_ir_megabytes
        budget.apply(compiler)
        compiler.resident_ir_megabytes.should eq(119)
      end
    end

    context "just past the boundary" do
      it "tightens resident IR and suppresses the floor one byte below the unflagged cap" do
        compiler = Crystal::Compiler.new
        cap = Crystal::MemoryBudget::DEFAULT_CEILING_BYTES.to_i64
        Crystal::MemoryBudget.new(cap).apply(compiler, explicit: false)
        compiler.resident_ir_megabytes.should eq(256)
        Crystal::GCTuning.keeps_front_end_floor_below_tight_heap?.should be_true
        Crystal::MemoryBudget.new(cap - 1).apply(compiler, explicit: false)
        compiler.resident_ir_megabytes.should eq(119)
        Crystal::GCTuning.keeps_front_end_floor_below_tight_heap?.should be_false
      end
    end
  end

  {% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
    it "reports positive live OS resident bytes on supported hosts" do
      Crystal::GCTuning.resident_bytes.should be > 0
      Crystal::GCTuning.process_memory_bytes.should be > 0
    end

    it "serializes ObjectStage::ReleasePartitionsJob cleanly across JSON handoff" do
      pre_simplify_job = Crystal::Compiler::ObjectStage::ReleasePartitionsJob.new(
        part_count: 8,
        release_partition_workers: 2,
        memory_budget_bytes: 3_000_000_000_u64,
        memory_budget_explicit: true,
        bc_flags_changed: false,
        no_cache: false,
        incremental: true,
        strips_private_symbols: false,
        unoptimized_bitcode_filename: "/tmp/_main.o3.1234.handoff.bc",
      )
      Crystal::Compiler::ObjectStage::ReleasePartitionsJob.from_json(pre_simplify_job.to_json).should eq(pre_simplify_job)

      post_split_job = Crystal::Compiler::ObjectStage::ReleasePartitionsJob.new(
        part_count: 8,
        release_partition_workers: 2,
        memory_budget_bytes: 4_000_000_000_u64,
        memory_budget_explicit: false,
        bc_flags_changed: false,
        no_cache: false,
        incremental: true,
        strips_private_symbols: false,
        bitcode_bytesize: 148_897_792_u64,
        simplification_seconds: 1.25,
        split_seconds: 0.75,
        list_of_input_filenames: ["/tmp/p0.input.bc", "/tmp/p1.input.bc"],
      )
      Crystal::Compiler::ObjectStage::ReleasePartitionsJob.from_json(post_split_job.to_json).should eq(post_split_job)
    end

    it "compiles a partitioned release program end-to-end when Wave 1 spills bitcode, and refuses an impossible ceiling" do
      source = <<-CRYSTAL
        lib LibC
          fun putchar(character : Int32) : Int32
        end

        @[NoInline]
        def part_alpha(ch : Int32) : Int32
          LibC.putchar(ch)
          49
        end

        @[NoInline]
        def part_beta(ch : Int32) : Int32
          next_ch = part_alpha(ch)
          LibC.putchar(next_ch)
          10
        end

        @[NoInline]
        def part_gamma(ch : Int32) : Int32
          newline = part_beta(ch)
          LibC.putchar(newline)
          0
        end

        fun main(argc : Int32, argv : UInt8**) : Int32
          part_gamma(55)
        end
        CRYSTAL

      with_tempfile("memory_budget_spilled_partitions") do |directory|
        Dir.mkdir_p(directory)
        program_path = File.join(directory, "program.cr")
        File.write(program_path, source)
        executable = File.join(directory, "program_bin")
        cache_dir = File.join(directory, "cache")
        Dir.mkdir_p(cache_dir)

        with_env("CRYSTAL_CACHE_DIR": cache_dir) do
          live_rss = Crystal::GCTuning.process_memory_bytes
          spilling_budget = Crystal::MemoryBudget.new(live_rss.to_i64 + 256_i64 * 1024 * 1024)
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.release_units = 2
          compiler.release_partitions = true
          compiler.release_partition_workers = 1
          compiler.force_release_partition_spill = true
          compiler.prelude = "empty"
          compiler.debug = Crystal::Debug::None
          compiler.memory_budget = spilling_budget
          compiler.compile(Crystal::Compiler::Source.new(program_path, source), executable)

          Dir.glob(File.join(cache_dir, "**", "*.spill.bc")).should be_empty
          output = IO::Memory.new
          Process.run(executable, output: output).success?.should be_true
          output.to_s.should eq("71\n")

          # Impossible ceiling (1 MB, well below current process RSS + 1 partition): refused.
          impossible_compiler = Crystal::Compiler.new
          impossible_compiler.release!
          impossible_compiler.release_units = 2
          impossible_compiler.release_partitions = true
          impossible_compiler.prelude = "empty"
          impossible_compiler.debug = Crystal::Debug::None
          impossible_compiler.memory_budget = Crystal::MemoryBudget.new(1024_i64 * 1024)
          expect_raises(Crystal::CompilerError, "below the smallest possible release partition set") do
            impossible_compiler.compile(Crystal::Compiler::Source.new(program_path, source), "#{executable}_refused")
          end
        end
      end
    end
  {% end %}

  describe ".from_limits" do
    it "takes a cgroup v2 limit, and none for max" do
      with_tempfile("cgroup_v2") do |root|
        write_cgroup_files(root, {"docker/abc/memory.max" => "2147483648"})
        Crystal::MemoryBudget.from_limits("0::/docker/abc\n", root, nil, nil, PHYSICAL).try(&.bytes).should eq(2_i64 * GIBIBYTE)
      end
      with_tempfile("cgroup_v2_max") do |root|
        write_cgroup_files(root, {"docker/abc/memory.max" => "max", "docker/abc/memory.high" => "max"})
        Crystal::MemoryBudget.from_limits("0::/docker/abc\n", root, nil, nil, PHYSICAL).should be_nil
      end
    end

    it "takes the smallest limit of the group and the groups above it, memory.high included" do
      with_tempfile("cgroup_v2_parent") do |root|
        write_cgroup_files(root, {"runner.slice/memory.max" => "3221225472", "runner.slice/job/memory.max" => "max"})
        Crystal::MemoryBudget.from_limits("0::/runner.slice/job\n", root, nil, nil, PHYSICAL).try(&.bytes).should eq(3_i64 * GIBIBYTE)
        write_cgroup_files(root, {"runner.slice/job/memory.high" => "2147483648"})
        Crystal::MemoryBudget.from_limits("0::/runner.slice/job\n", root, nil, nil, PHYSICAL).try(&.bytes).should eq(2_i64 * GIBIBYTE)
      end
    end

    it "takes a cgroup v1 limit, under the memory controller alone or with others" do
      with_tempfile("cgroup_v1") do |root|
        write_cgroup_files(root, {"memory/job/memory.limit_in_bytes" => "1610612736"})
        Crystal::MemoryBudget.from_limits("5:memory:/job\n", root, nil, nil, PHYSICAL).try(&.bytes).should eq(1536_i64 * 1024 ** 2)
        Crystal::MemoryBudget.from_limits("12:pids:/job\n3:cpu,memory:/job\n", root, nil, nil, PHYSICAL).try(&.bytes).should eq(1536_i64 * 1024 ** 2)
      end
    end

    it "takes no limit from cgroup v1's unlimited value or from a limit at or above the machine's memory" do
      with_tempfile("cgroup_v1_unlimited") do |root|
        write_cgroup_files(root, {"memory/job/memory.limit_in_bytes" => "9223372036854771712"})
        Crystal::MemoryBudget.from_limits("5:memory:/job\n", root, nil, nil, PHYSICAL).should be_nil
        write_cgroup_files(root, {"memory/job/memory.limit_in_bytes" => PHYSICAL.to_s})
        Crystal::MemoryBudget.from_limits("5:memory:/job\n", root, nil, nil, PHYSICAL).should be_nil
      end
    end

    it "takes no limit from missing files or malformed lines" do
      with_tempfile("cgroup_missing") do |root|
        Dir.mkdir_p(root)
        Crystal::MemoryBudget.from_limits("0::/docker/abc\n", root, nil, nil, PHYSICAL).should be_nil
        Crystal::MemoryBudget.from_limits("not a cgroup line\n", root, nil, nil, PHYSICAL).should be_nil
        Crystal::MemoryBudget.from_limits(nil, root, nil, nil, PHYSICAL).should be_nil
        write_cgroup_files(root, {"docker/abc/memory.max" => "2147483648"})
        Crystal::MemoryBudget.from_limits("not a cgroup line\n0::/docker/abc\n", root, nil, nil, PHYSICAL).try(&.bytes).should eq(2_i64 * GIBIBYTE)
      end
    end

    it "takes the address-space and data limits, but not RLIM_INFINITY" do
      with_tempfile("cgroup_none") do |root|
        Dir.mkdir_p(root)
        Crystal::MemoryBudget.from_limits(nil, root, UInt64::MAX, UInt64::MAX, PHYSICAL).should be_nil
        Crystal::MemoryBudget.from_limits(nil, root, UInt64::MAX, 3_u64 * 1024 ** 3, PHYSICAL).try(&.bytes).should eq(3_i64 * GIBIBYTE)
        Crystal::MemoryBudget.from_limits(nil, root, 2_u64 * 1024 ** 3, 3_u64 * 1024 ** 3, PHYSICAL).try(&.bytes).should eq(2_i64 * GIBIBYTE)
      end
    end

    it "raises a limit below 256 MB to the smallest budget" do
      with_tempfile("cgroup_small") do |root|
        write_cgroup_files(root, {"memory.max" => "104857600"})
        Crystal::MemoryBudget.from_limits("0::/\n", root, nil, nil, PHYSICAL).try(&.bytes).should eq(Crystal::MemoryBudget::MINIMUM_BYTES)
      end
    end
  end

  {% unless flag?(:linux) %}
    it "takes no budget from the system outside Linux" do
      Crystal::MemoryBudget.from_system_limit.should be_nil
    end
  {% end %}

  it "keeps the default IR in memory for a large budget" do
    Crystal::MemoryBudget.parse("16G").resident_ir_megabytes.should eq(Crystal::Compiler::DEFAULT_RESIDENT_IR_MEGABYTES)
  end
end

describe Crystal::VirtualFile do
  it "keeps a long expansion in the macro source store and reads it back" do
    text = "def foo\n  1\nend\n" * 100
    store = Crystal::MacroSourceStore.open.should_not be_nil
    file = Crystal::VirtualFile.new(Crystal::Macro.new("long", [] of Crystal::Arg, Crystal::Nop.new), text, nil, store)
    file.source_in_heap.should be_nil
    file.source.should eq(text)
    other = Crystal::VirtualFile.new(Crystal::Macro.new("other", [] of Crystal::Arg, Crystal::Nop.new), text.upcase, nil, store)
    other.source.should eq(text.upcase)
    file.source.should eq(text)
  end

  it "keeps a short expansion in the heap" do
    file = Crystal::VirtualFile.new(Crystal::Macro.new("short", [] of Crystal::Arg, Crystal::Nop.new), "def foo; end", nil, Crystal::MacroSourceStore.open)
    file.source_in_heap.should eq("def foo; end")
    file.source.should eq("def foo; end")
  end

  it "has no text once released" do
    file = Crystal::VirtualFile.new(Crystal::Macro.new("long", [] of Crystal::Arg, Crystal::Nop.new), "x = 1\n" * 100, nil, Crystal::MacroSourceStore.open)
    file.release_source
    file.source.should eq("")
    file.source_in_heap.should be_nil
  end
end

describe Crystal::Compiler do
  describe "#memory_budget=" do
    it "marks an assigned budget explicit" do
      compiler = Crystal::Compiler.new
      compiler.memory_budget = Crystal::MemoryBudget.parse("1G")
      compiler.memory_budget_explicit?.should be_true
    end

    context "at the boundary" do
      it "uses the smallest budget for partition planning" do
        compiler = Crystal::Compiler.new
        compiler.memory_budget = Crystal::MemoryBudget.parse("256M")
        compiler.release_partition_ceiling_bytes.should eq(Crystal::MemoryBudget::MINIMUM_BYTES)
      end
    end

    context "just past the boundary" do
      it "restores automatic sizing when cleared" do
        compiler = Crystal::Compiler.new
        automatic = compiler.release_partition_ceiling_bytes
        compiler.memory_budget = Crystal::MemoryBudget.parse("8G")
        compiler.memory_budget = nil
        compiler.memory_budget_explicit?.should be_false
        compiler.release_partition_ceiling_bytes.should eq(automatic)
      end
    end
  end

  describe "#needs_raw_partition_handoff?" do
    it "hands off at the minimum even with the 110 MiB resident on Linux" do
      compiler = Crystal::Compiler.new
      compiler.memory_budget = Crystal::MemoryBudget.parse("256M")
      compiler.needs_raw_partition_handoff?(115_343_360_u64).should be_true
    end

    context "at the boundary" do
      it "reserves the minimum even without a live reading and accepts an exact three-fifths share above it" do
        compiler = Crystal::Compiler.new
        compiler.memory_budget = Crystal::MemoryBudget.new(Crystal::MemoryBudget::MINIMUM_BYTES)
        compiler.needs_raw_partition_handoff?(0_u64).should be_true
        compiler.memory_budget = Crystal::MemoryBudget.new(4_000_000_000_i64)
        compiler.needs_raw_partition_handoff?(2_400_000_000_u64).should be_false
      end
    end

    context "just past the boundary" do
      it "uses live pressure one byte above the reserve and hands off one byte above the share" do
        compiler = Crystal::Compiler.new
        compiler.memory_budget = Crystal::MemoryBudget.new(Crystal::MemoryBudget::MINIMUM_BYTES + 1)
        compiler.needs_raw_partition_handoff?(0_u64).should be_false
        compiler.memory_budget = Crystal::MemoryBudget.new(4_000_000_000_i64)
        compiler.needs_raw_partition_handoff?(2_400_000_001_u64).should be_true
        compiler.needs_raw_partition_handoff?(UInt64::MAX).should be_true
      end
    end
  end

  describe "#release_partitions_fit_in_memory?" do
    it "accounts for all held modules and one working set" do
      compiler = Crystal::Compiler.new
      compiler.memory_budget = Crystal::MemoryBudget.parse("1G")
      compiler.release_partitions_fit_in_memory?(2, 1024_u64, 0_u64).should be_true
    end

    context "at the boundary" do
      it "admits an exact fit" do
        compiler = Crystal::Compiler.new
        compiler.memory_budget = Crystal::MemoryBudget.new(16_i64 * 1024 * 1024 + 88)
        compiler.release_partitions_fit_in_memory?(2, 2_u64, 0_u64).should be_true
      end
    end

    context "just past the boundary" do
      it "spills when an additional byte is already resident" do
        compiler = Crystal::Compiler.new
        compiler.memory_budget = Crystal::MemoryBudget.new(16_i64 * 1024 * 1024 + 88)
        compiler.release_partitions_fit_in_memory?(2, 2_u64, 1_u64).should be_false
      end
    end
  end

  describe "#release_partition_worker_count" do
    it "applies the automatic budget to an explicit worker request" do
      compiler = Crystal::Compiler.new
      compiler.n_threads = 8
      compiler.release_partition_workers = 3
      compiler.memory_budget.should be_nil
      compiler.release_partition_worker_count(8, 0_u64, 0_u64).should eq(3_u32)
      compiler.release_partition_schedule(8, 1_073_741_824_u64, 0_u64).should eq(Crystal::Compiler::ReleasePartitionSchedule.new(1, true))
    end

    context "at the boundary" do
      it "caps three requested workers at a single thread" do
        compiler = Crystal::Compiler.new
        compiler.n_threads = 1
        compiler.release_partition_workers = 3
        compiler.release_partition_worker_count(8, 0_u64, 0_u64).should eq(1_u32)
      end
    end

    context "just past the boundary" do
      it "rejects counts outside the compiler index range" do
        compiler = Crystal::Compiler.new
        [0_u32, 2_147_483_648_u32].each do |count|
          expect_raises(Crystal::CompilerError, "Release partition count must be between 1 and 2147483647, got #{count}") do
            compiler.release_partition_worker_count(count, 0_u64, 0_u64)
          end
        end
      end
    end
  end

  describe "#minimum_release_partition_ceiling_bytes" do
    it "charges the last partial share even at the largest supported count" do
      compiler = Crystal::Compiler.new
      compiler.minimum_release_partition_ceiling_bytes(2_147_483_647_u32, UInt64::MAX, 0_u64).should eq(549772591424_u64)
    end

    context "at the boundary" do
      it "accepts exactly the largest minimum" do
        Crystal::Compiler.new.minimum_release_partition_ceiling_bytes(1, 1_u64, UInt64::MAX - 16_777_280).should eq(UInt64::MAX)
      end
    end

    context "just past the boundary" do
      it "refuses an unrepresentable minimum before choosing workers" do
        compiler = Crystal::Compiler.new
        message = "Release partition minimum exceeds 18446744073709551615 bytes"
        expect_raises(Crystal::CompilerError, message) { compiler.minimum_release_partition_ceiling_bytes(1, 1_u64, UInt64::MAX - 16_777_279) }
        expect_raises(Crystal::CompilerError, message) { compiler.release_partition_schedule(2, UInt64::MAX, 0_u64) }
        compiler.release_partitions_fit_in_memory?(2, UInt64::MAX, 0_u64).should be_false
      end
    end
  end

  describe "#release_partition_schedule" do
    it "bounds concurrency by the requested worker count" do
      compiler = Crystal::Compiler.new
      compiler.n_threads = 4
      compiler.memory_budget = Crystal::MemoryBudget.parse("1G")
      compiler.release_partition_workers = 2
      compiler.release_partition_schedule(4, 100_u64, 0_u64).worker_count.should eq(2)
    end

    context "at the boundary" do
      it "admits exactly one spilled worker" do
        compiler = Crystal::Compiler.new
        compiler.memory_budget = Crystal::MemoryBudget.new(16_i64 * 1024 * 1024 + 64)
        schedule = compiler.release_partition_schedule(2, 2_u64, 0_u64)
        schedule.worker_count.should eq(1)
        schedule.spills_optimized_bitcode?.should be_true
      end
    end

    context "just past the boundary" do
      it "refuses a one-byte shortfall even with the old spill switch set" do
        with_env("CRYSTAL_RELEASE_PARTITION_SPILL": "0") do
          compiler = Crystal::Compiler.new
          compiler.memory_budget = Crystal::MemoryBudget.new(16_i64 * 1024 * 1024 + 63)
          expect_raises(Crystal::CompilerError, "below the smallest possible release partition set") do
            compiler.release_partition_schedule(2, 2_u64, 0_u64)
          end
        end
      end
    end
  end
end

describe "release partition scratch ownership" do
  describe "#with_scratch_cleanup" do
    it "removes a raw input after a local return" do
      with_tempfile("raw.handoff.bc") do |raw|
        File.write(raw, "pending")
        job = scratch_job(raw, [] of String)
        job.with_scratch_cleanup { File.read(raw).should eq("pending") }
        File.exists?(raw).should be_false
      end
    end

    context "at the boundary" do
      it "allows the consumer to remove the final input first" do
        with_tempfile("part.input.bc") do |part|
          File.write(part, "pending")
          scratch_job(nil, [part]).with_scratch_cleanup { File.delete?(part).should be_true }
          File.exists?(part).should be_false
        end
      end
    end

    context "just past the boundary" do
      it "cleans each handoff representation and propagates preparation failures" do
        with_tempfile("failed-handoff") do |directory|
          Dir.mkdir_p(directory)
          raw = File.join(directory, "raw.handoff.bc")
          split = File.join(directory, "part.input.bc")
          [scratch_job(raw, [] of String), scratch_job(nil, [split])].each do |job|
            expect_raises(IO::Error, "handoff write failed") do
              job.with_scratch_cleanup do
                File.write(job.unoptimized_bitcode_filename || split, "partial")
                raise IO::Error.new("handoff write failed")
              end
            end
            Dir.glob(File.join(directory, "*.bc")).should be_empty
          end
        end
      end
    end
  end
end

private def scratch_job(raw : String?, list_of_inputs : Array(String))
  Crystal::Compiler::ObjectStage::ReleasePartitionsJob.new(
    part_count: 1, release_partition_workers: nil, memory_budget_bytes: nil,
    memory_budget_explicit: false, bc_flags_changed: false, no_cache: false,
    incremental: false, strips_private_symbols: false,
    unoptimized_bitcode_filename: raw, list_of_input_filenames: list_of_inputs)
end

describe Crystal::Compiler::CompilationUnit do
  describe "#compile_release_partitions" do
    it "propagates a failed handoff and cleans the raw file before returning" do
      with_tempfile("handoff-write-failure") do |directory|
        Dir.mkdir_p(directory)
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.memory_budget = Crystal::MemoryBudget.new(1_i64)
        mod = LLVM::Context.new.new_module("handoff")
        unit = Crystal::Compiler::CompilationUnit.new(compiler, "", mod, directory, true, 2)
        expect_raises(IO::Error, "handoff fixture") do
          unit.compile_release_partitions do |job|
            path = job.unoptimized_bitcode_filename || fail "expected a raw job"
            File.exists?(path).should be_true
            raise IO::Error.new("handoff fixture")
          end
        end
        Dir.glob(File.join(directory, "*.handoff.bc")).should be_empty
      end
    end

    context "at the boundary of an unavailable exec target" do
      {% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
        it "reloads raw bitcode when exec fails before simplification and removes all scratch files" do
          with_tempfile("raw-handoff-fallback") do |directory|
            Dir.mkdir_p(directory)
            source = "fun main(argc : Int32, argv : UInt8**) : Int32; 42; end"
            program = File.join(directory, "main.cr")
            File.write(program, source)
            executable = File.join(directory, "main")
            with_env("CRYSTAL_CACHE_DIR": directory) do
              compiler = Crystal::Compiler.new
              compiler.release!
              compiler.release_units = 2
              compiler.release_partitions = true
              compiler.release_module_bitcode = false
              compiler.object_stage_handoff = true
              compiler.codegen_worker_executable = File.join(directory, "missing-worker")
              compiler.prelude = "empty"
              compiler.debug = Crystal::Debug::None
              # Force the 3/5 trigger even in a small spec process. An implicit
              # budget permits the minimum one-worker fallback.
              compiler.memory_budget = Crystal::MemoryBudget.new(1_i64)
              compiler.memory_budget_explicit = false
              input = Crystal::Compiler::Source.new(program, source)
              compiler.compile(input, executable)
              Process.run(executable).exit_code.should eq(42)
              compiler.program?.should_not be_nil
              compiler.no_cache = true
              compiler.build(input, executable)
              compiler.program?.should be_nil
              Process.run(executable).exit_code.should eq(42)
              %w(*.handoff.bc *.input.bc *.spill.bc object-stage-handoff.json).each do |pattern|
                Dir.glob(File.join(directory, "**", pattern)).should be_empty
              end
            end
          end
        end
      {% end %}
    end

    context "just past the boundary of a complete split job" do
      it "reports the missing input before indexing and deletes the remaining file" do
        with_tempfile("short-input-list") do |directory|
          Dir.mkdir_p(directory)
          part = File.join(directory, "only.input.bc")
          File.write(part, "incomplete")
          compiler = Crystal::Compiler.new
          unit = Crystal::Compiler::CompilationUnit.new(compiler, "", nil, directory, true, 2)
          expect_raises(Crystal::CompilerError, "Expected 2 release partition inputs, got 1") do
            unit.compile_release_partitions(scratch_job(nil, [part])) { fail "already split" }
          end
          File.exists?(part).should be_false
        end
      end
    end
  end
end

describe Crystal::Compiler do
  describe "#compile_configure_program" do
    it "configures the program before the compiler checks its source" do
      compiler = Crystal::Compiler.new
      compiler.no_codegen = true
      compiler.prelude = "empty"
      configured = false
      compiler.compile_configure_program(Crystal::Compiler::Source.new("configure.cr", "42"), "configure") do
        configured = true
      end
      configured.should be_true
    end

    context "at the boundary" do
      it "accepts an empty source while checking under a memory budget" do
        compiler = Crystal::Compiler.new
        compiler.no_codegen = true
        compiler.prelude = "empty"
        compiler.memory_budget = Crystal::MemoryBudget.parse("256M")
        result = compiler.compile_configure_program(Crystal::Compiler::Source.new("empty.cr", ""), "empty") { }
        result.program.should be(compiler.program)
      end
    end

    context "just past the boundary" do
      it "propagates a configuration failure before code generation" do
        with_tempfile("failed-configure") do |output|
          compiler = Crystal::Compiler.new
          expect_raises(Crystal::CompilerError, "configuration failed") do
            compiler.compile_configure_program(Crystal::Compiler::Source.new("failed.cr", ""), output) do
              raise Crystal::CompilerError.new("configuration failed")
            end
          end
          File.exists?(output).should be_false
        end
      end
    end
  end
end

# Inspect real partition objects from the spec binary. Each fixture uses a
# single permit, so its observations are ordered even on the threaded path.
class Crystal::Compiler::CompilationUnit
  private class ReleasePartition
    def spec_resident? : Bool
      !@context.nil? && !@llvm_mod.nil?
    end

    def spec_released? : Bool
      @context.nil? && @llvm_mod.nil?
    end
  end

  def check_partition_lifetime(mod : LLVM::Module) : Nil
    partition = ReleasePartition.new(1, object_names[1], partition_record_name(1))
    path = "#{partition.object_name}.#{Process.pid}.spill.bc"
    begin
      partition.spec_released?.should be_true
      File.exists?(path).should be_false
      partition.load(mod.write_bitcode_to_memory_buffer, hashes: false)
      partition.spec_resident?.should be_true
      original = partition.llvm_mod.to_s
      partition.spill_to_file
      partition.spec_released?.should be_true
      File.exists?(path).should be_true
      partition.index.should eq(1)
      partition.reload_if_spilled
      partition.spec_resident?.should be_true
      # LLVM records the source path as the module identifier on reload.
      partition.llvm_mod.to_s.should eq("; ModuleID = '#{path}'\n#{original}")
      File.exists?(path).should be_false
      partition.index.should eq(1)
    ensure
      partition.dispose
      partition.cleanup_spill_file
    end
    partition.spec_released?.should be_true
    partition.index.should eq(1)
  end

  getter spec_events = [] of Symbol
  getter spec_copies = [] of Int32
  getter spec_finishes = [] of Int32
  @spec_directory_failure = false
  @spec_reload_failure = false
  @spec_previous_emission : ReleasePartition?

  def run_one_permit_waves(mod : LLVM::Module, *, deletion_failure : Bool, reload_failure : Bool = false) : Nil
    @spec_reload_failure = reload_failure
    @spec_directory_failure = deletion_failure
    schedule = Crystal::Compiler::ReleasePartitionSchedule.new(1, true)
    compile_partition_waves(schedule, Time.instant,
      dispose_inputs: -> {
        @spec_events << :dispose_inputs
        nil
      },
      load_input: ->(index : Int32) {
        buffer = mod.write_bitcode_to_memory_buffer
        @spec_copies << index
        @spec_events << :copy
        buffer
      })
  end

  private def prepare_partition(partition : ReleasePartition) : Nil
    @spec_events << :prepare unless @spec_copies.empty?
    previous_def
  end

  private def finish_partition(partition : ReleasePartition, list_of_partitions : Array(ReleasePartition)) : Nil
    return previous_def if @spec_copies.empty?

    if previous = @spec_previous_emission
      previous.spec_released?.should be_true
      previous.index.should eq(@spec_finishes.last)
      previous.index.should_not eq(partition.index)
      @spec_events << :previous_released
    end
    @spec_previous_emission = partition
    @spec_finishes << partition.index
    @spec_events << :finish
    partition.spec_released?.should be_true
    if @spec_directory_failure || @spec_reload_failure
      # A directory in place of the spill makes every unlink fail, including
      # the final retry. The other emission must still receive the permit.
      path = "#{partition.object_name}.#{Process.pid}.spill.bc"
      File.delete?(path).should be_true
      Dir.mkdir(path)
      return unless @spec_reload_failure
    end
    previous_def
    partition.spec_resident?.should be_true
  end
end

private def with_partition_waves(&) : Nil
  with_tempfile("partition-waves") do |directory|
    Dir.mkdir_p(directory)
    compiler = Crystal::Compiler.new
    compiler.release!
    compiler.straight_through = true
    compiler.debug = Crystal::Debug::None
    context = LLVM::Context.new
    mod = context.new_module("waves")
    mod.target = compiler.codegen_target.to_s
    unit = Crystal::Compiler::CompilationUnit.new(compiler, "", nil, directory, true, 2)
    begin
      yield unit, mod, directory
    ensure
      context.dispose
      Dir.glob(File.join(directory, "*.spill.bc")).each do |path|
        Dir.delete(path) if Dir.exists?(path)
        Crystal::Compiler::ReleasePartitionScratch.delete(path)
      end
    end
  end
end

describe Crystal::Compiler::CompilationUnit do
  describe "#compile_partition_waves" do
    it "disposes the context on spill and reloads exactly the same partition" do
      with_partition_waves do |unit, mod, directory|
        unit.check_partition_lifetime(mod)
        Dir.glob(File.join(directory, "*.spill.bc")).should be_empty
      end
    end

    context "at the boundary of the final input copy" do
      it "disposes the inputs before preparing the last copy and drains both emissions" do
        with_partition_waves do |unit, mod, directory|
          unit.spec_events.should be_empty
          unit.run_one_permit_waves(mod, deletion_failure: false)
          unit.spec_copies.sort.should eq([0, 1])
          unit.spec_finishes.sort.should eq([0, 1])
          {% if flag?(:without_mt) %}
            unit.spec_events.should eq([:copy, :prepare, :copy, :prepare, :dispose_inputs, :finish, :previous_released, :finish, :dispose_inputs])
          {% else %}
            unit.spec_events.should eq([:copy, :prepare, :copy, :dispose_inputs, :prepare, :finish, :previous_released, :finish, :dispose_inputs])
          {% end %}
          Dir.glob(File.join(directory, "*.spill.bc")).should be_empty
        end
      end
    end

    context "just past the boundary of a removable spill file" do
      {% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
        it "preserves the real spill reload error through a second failure during deletion" do
          with_partition_waves do |unit, mod, directory|
            unit.spec_finishes.should be_empty
            failure = expect_raises(Exception, "Is a directory") do
              unit.run_one_permit_waves(mod, deletion_failure: false, reload_failure: true)
            end
            failure.class.should eq(Exception)
            failure.message.should eq("Is a directory")
            {% if flag?(:without_mt) %}
              unit.spec_finishes.should eq([0])
            {% else %}
              unit.spec_finishes.sort.should eq([0, 1])
            {% end %}
            unit.spec_events.last.should eq(:dispose_inputs)
            paths = Dir.glob(File.join(directory, "*.spill.bc"))
            paths.size.should eq(unit.spec_finishes.size)
            paths.each do |path|
              Dir.exists?(path).should be_true
              Dir.delete(path)
              File.write(path, "retry")
            end
            Crystal::Compiler::ReleasePartitionScratch.delete_all
            Dir.glob(File.join(directory, "*.spill.bc")).should be_empty
          end
        end
      {% end %}

      it "propagates the deletion error and returns the sole permit to any waiting worker" do
        with_partition_waves do |unit, mod, directory|
          unit.spec_finishes.should be_empty
          error = expect_raises(File::Error, ".spill.bc") do
            unit.run_one_permit_waves(mod, deletion_failure: true)
          end
          error.message.to_s.should contain("Error deleting file")
          {% if flag?(:without_mt) %}
            unit.spec_finishes.should eq([0])
            Dir.glob(File.join(directory, "*.spill.bc")).size.should eq(1)
          {% else %}
            unit.spec_finishes.sort.should eq([0, 1])
            Dir.glob(File.join(directory, "*.spill.bc")).size.should eq(2)
          {% end %}
          unit.spec_events.last.should eq(:dispose_inputs)
        end
      end
    end
  end
end

{% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
  describe Crystal::Compiler::ObjectStage do
    describe "#perform" do
      it "links locally after the split exec fails and restores the inherited build lock" do
        with_tempfile("split-exec") do |directory|
          Dir.mkdir_p(directory)
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.debug = Crystal::Debug::None
          raw = File.join(directory, "raw.handoff.bc")
          ir = File.join(directory, "main.ll")
          File.write(ir, "define i32 @main() { ret i32 42 }\n")
          context = LLVM::Context.new
          begin
            mod = context.parse_ir(LLVM::MemoryBuffer.from_file(ir))
            mod.target = compiler.codegen_target.to_s
            mod.write_bitcode_to_file(raw).should eq(0)
          ensure
            context.dispose
          end
          job = scratch_job(raw, [] of String).copy_with(part_count: 2_u32,
            memory_budget_bytes: 268_435_456_u64, explicit_units: true)
          unit = Crystal::Compiler::CompilationUnit.new(compiler, "", nil, directory, true, 2)
          executable = File.join(directory, "program")
          lock_path = File.join(directory, "compiler.lock")
          File.open(lock_path, "w") do |lock|
            lock.flock_exclusive do
              lock.close_on_exec = false
              handoff = Crystal::Compiler::ObjectStage::Handoff.new(
                worker_executable: File.join(directory, "missing-second-worker"),
                settings: Crystal::CodegenWorker::Settings.from_compiler(compiler),
                list_of_jobs: [] of Crystal::CodegenWorker::Job,
                thread_count: 1, memory_budget_bytes: 268_435_456_i64,
                linker_name: "cc", linker_command: "cc -o program #{unit.object_filenames.join(" ")}",
                list_of_linker_arguments: nil, output_directory: directory, output_filename: executable,
                writes_dwarf_companion: false, cleans_cache_directory: false,
                lock_file_descriptor: lock.fd, verbose: false, color: false, stats: false,
                progress: false, stage_number: 16, stage_started_at_unix_ms: Time.utc.to_unix_ms,
                stage_progress: 0, stage_progress_total: 1,
                list_of_unit_summaries: [] of Crystal::Compiler::ObjectStage::UnitSummary,
                stats_report_before_codegen: "", stats_report_after_codegen: "",
                pending_incremental_cache_filename: nil, list_of_warnings: [] of String,
                error_on_warnings: true, release_partitions_job: job)
              stage = Crystal::Compiler::ObjectStage.new(handoff, compiler, Crystal::ProgressTracker.new)
              lock.close_on_exec?.should be_false
              stage.perform
              stage.spec_attempted_split_exec?.should be_true
              lock.close_on_exec?.should be_true
              File.open(lock_path, "w") do |contender|
                expect_raises(IO::Error) { contender.flock_exclusive(blocking: false) }
              end
              compiler.release_units_follow_machine?.should be_false
              compiler.release_units.should eq(2)
              Process.run(executable).exit_code.should eq(42)
              %w(*.handoff.bc *.input.bc *.spill.bc object-stage-handoff.json).each do |pattern|
                Dir.glob(File.join(directory, pattern)).should be_empty
              end
            end
          end
        end
      end
    end
  end

  class Crystal::Compiler::ObjectStage
    def spec_attempted_split_exec? : Bool
      job = @handoff.release_partitions_job
      !!(job && job.follows_raw_handoff && job.list_of_input_filenames.size == 2)
    end
  end
{% end %}

describe Crystal::Compiler::ReleasePartitionScratch do
  describe ".track" do
    it "registers an input only once and removes it on signal cleanup" do
      with_tempfile("tracked-input") do |path|
        File.write(path, "pending")
        2.times { Crystal::Compiler::ReleasePartitionScratch.track(path) }
        File.exists?(path).should be_true
        Crystal::Compiler::ReleasePartitionScratch.delete_all
        File.exists?(path).should be_false
      end
    end

    context "at the boundary of an absent file" do
      it "allows a consumer to remove the file first" do
        with_tempfile("absent-input") do |path|
          Crystal::Compiler::ReleasePartitionScratch.track(path)
          Crystal::Compiler::ReleasePartitionScratch.delete(path)
          File.exists?(path).should be_false
        end
      end
    end

    context "just past the boundary of a removable file" do
      it "keeps the path registered when unlink fails" do
        with_tempfile("blocked-input") do |path|
          Dir.mkdir_p(path)
          Crystal::Compiler::ReleasePartitionScratch.track(path)
          expect_raises(File::Error, "Error deleting file") { Crystal::Compiler::ReleasePartitionScratch.delete(path) }
          Dir.delete(path)
          File.write(path, "retry")
          Crystal::Compiler::ReleasePartitionScratch.delete_all
          File.exists?(path).should be_false
        end
      end
    end
  end
end

describe Crystal::Compiler::ObjectStage::ReleasePartitionsJob do
  around_each do |example|
    with_gc_tuning_state_restored { example.run }
  end

  describe "#apply_to" do
    it "keeps missing optional settings unset and refuses a missing required count" do
      compiler = Crystal::Compiler.new
      job = scratch_job(nil, [] of String)
      job.apply_to(compiler).should eq(1_u32)
      compiler.release_partition_workers.should be_nil
      compiler.memory_budget.should be_nil
      expect_raises(JSON::SerializableError, "Missing JSON attribute: part_count") do
        Crystal::Compiler::ObjectStage::ReleasePartitionsJob.from_json(%({"memory_budget_explicit":false,"bc_flags_changed":false,"no_cache":false,"incremental":false,"strips_private_symbols":false}))
      end
    end

    context "at the boundary of the signed compiler settings" do
      it "accepts the largest part count before allocation" do
        compiler = Crystal::Compiler.new
        job = scratch_job(nil, [] of String).copy_with(part_count: 2_147_483_647_u32, explicit_units: true)
        job.apply_to(compiler).should eq(2_147_483_647_u32)
        compiler.release_units.should eq(Int32::MAX)
      end

      it "accepts the largest worker count" do
        compiler = Crystal::Compiler.new
        scratch_job(nil, [] of String).copy_with(release_partition_workers: 2_147_483_647_u32).apply_to(compiler)
        compiler.release_partition_workers.should eq(Int32::MAX)
      end

      it "accepts the unlimited sentinel" do
        compiler = Crystal::Compiler.new
        scratch_job(nil, [] of String).copy_with(memory_budget_bytes: Int64::MAX.to_u64).apply_to(compiler)
        compiler.memory_budget.should eq(Crystal::MemoryBudget.parse_ceiling("none"))
      end
    end

    context "just past the boundary of the signed compiler settings" do
      [0_u32, 2_147_483_648_u32].each do |count|
        it "refuses #{count} parts before changing the compiler" do
          compiler = Crystal::Compiler.new
          job = scratch_job(nil, [] of String).copy_with(part_count: count)
          message = "Release partition count must be between 1 and 2147483647, got #{count}"
          expect_raises(Crystal::CompilerError, message) { job.apply_to(compiler) }.message.should eq(message)
          compiler.release?.should be_false
        end

        it "refuses #{count} workers before changing the compiler" do
          compiler = Crystal::Compiler.new
          job = scratch_job(nil, [] of String).copy_with(release_partition_workers: count)
          message = "Invalid release partition worker count: #{count}"
          expect_raises(Crystal::CompilerError, message) { job.apply_to(compiler) }.message.should eq(message)
          compiler.release?.should be_false
        end
      end

      it "refuses the first larger budget before changing the compiler" do
        compiler = Crystal::Compiler.new
        job = scratch_job(nil, [] of String).copy_with(memory_budget_bytes: Int64::MAX.to_u64 + 1)
        message = "Invalid handoff memory budget: 9223372036854775808"
        expect_raises(Crystal::CompilerError, message) { job.apply_to(compiler) }.message.should eq(message)
        compiler.release?.should be_false
        compiler.memory_budget.should be_nil
      end
    end
  end
end

describe Crystal::Compiler::ReleasePartitionScratch do
  describe ".delete_all" do
    it "removes later files and keeps the failed path available for retry" do
      with_tempfile("failed-cleanup", "later-cleanup") do |first, last|
        Dir.mkdir_p(first)
        File.write(last, "later")
        Crystal::Compiler::ReleasePartitionScratch.track(first)
        Crystal::Compiler::ReleasePartitionScratch.track(last)
        expect_raises(File::Error, first) { Crystal::Compiler::ReleasePartitionScratch.delete_all }
        File.exists?(last).should be_false
        Dir.delete(first)
        File.write(first, "retry")
        Crystal::Compiler::ReleasePartitionScratch.delete_all
        File.exists?(first).should be_false
      end
    end

    context "at the boundary of an empty list" do
      it "leaves other registered files alone" do
        with_tempfile("held-input") do |path|
          File.write(path, "pending")
          Crystal::Compiler::ReleasePartitionScratch.track(path)
          Crystal::Compiler::ReleasePartitionScratch.delete_all([] of String)
          File.read(path).should eq("pending")
          Crystal::Compiler::ReleasePartitionScratch.delete_all
          File.exists?(path).should be_false
        end
      end
    end

    context "just past the boundary of a removable path" do
      it "preserves the compilation failure and still cleans every later input" do
        with_tempfile("failed-input", "later-input") do |first, last|
          Dir.mkdir_p(first)
          File.write(last, "later")
          job = scratch_job(nil, [first, last])
          primary = Crystal::CompilerError.new("failed during handoff")
          expect_raises(Crystal::CompilerError, "failed during handoff") do
            job.with_scratch_cleanup { raise primary }
          end.should be(primary)
          File.exists?(last).should be_false
          Dir.delete(first)
        end
      end
    end
  end
end

{% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
  private def with_reserved_partition_output(&) : Nil
    with_tempfile("reserved-release") do |directory|
      Dir.mkdir_p(directory)
      with_env("CRYSTAL_CACHE_DIR": directory) do
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = 2
        compiler.release_module_bitcode = false
        compiler.object_stage_handoff = true
        compiler.codegen_worker_executable = File.join(directory, "missing-worker")
        compiler.prelude = "empty"
        compiler.debug = Crystal::Debug::None
        compiler.memory_budget = Crystal::MemoryBudget.new(1_i64)
        compiler.memory_budget_explicit = false
        text = "fun main(argc : Int32, argv : UInt8**) : Int32; 42; end"
        path = File.join(directory, "main.cr")
        File.write(path, text)
        source = Crystal::Compiler::Source.new(path, text)
        reservation = Crystal::TempExecutable::Reservation.new("release", directory)
        begin
          # A handoff would try to write this directory as a JSON file.
          cache = Crystal::CacheDir.instance.directory_for([source])
          sentinel = File.join(cache, "object-stage-handoff.json")
          Dir.mkdir_p(sentinel)
          reservation.owns?(reservation.path).should be_true
          yield compiler, source, reservation
          Dir.exists?(sentinel).should be_true
        ensure
          reservation.cleanup
        end
      end
    end
  end

  describe Crystal::Compiler do
    describe "#build" do
      context "at the boundary of a reserved release output" do
        it "keeps a forced handoff in-process and closes the reservation after linking" do
          with_reserved_partition_output do |compiler, source, reservation|
            compiler.build([source], reservation)
            reservation.owns?(reservation.path).should be_false
            reservation.lost?.should be_false
            Process.run(reservation.path).exit_code.should eq(42)
            reservation.cleanup
            File.exists?(reservation.path).should be_false
          end
        end
      end

      context "just past the boundary of an owned release output" do
        it "refuses a replaced reservation under the output lock and preserves the replacement" do
          with_reserved_partition_output do |compiler, source, reservation|
            File.delete?(reservation.path)
            File.write(reservation.path, "replacement")
            expect_raises(Crystal::CompilerError, "lost temporary output reservation: #{reservation.path}") do
              compiler.build([source], reservation)
            end
            reservation.lost?.should be_true
            reservation.cleanup
            File.read(reservation.path).should eq("replacement")
          end
        end
      end
    end
  end
{% end %}

{% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
  class Crystal::Compiler::CompilationUnit
    def check_blocked_spill(mod : LLVM::Module, path : String) : Nil
      partition = ReleasePartition.new(1, object_names[1], partition_record_name(1))
      begin
        partition.load(mod.write_bitcode_to_memory_buffer, hashes: false)
        partition.spec_resident?.should be_true
        message = "Could not write release partition spill bitcode '#{path}'"
        expect_raises(Crystal::CompilerError, message) { partition.spill_to_file }.message.should eq(message)
        partition.spec_resident?.should be_true
        partition.index.should eq(1)
      ensure
        partition.dispose
      end
      partition.spec_released?.should be_true
    end
  end

  private def with_blocked_bitcode_path(path : String, &) : Nil
    Dir.mkdir(path)
    Dir.exists?(path).should be_true
    yield
    Dir.exists?(path).should be_true
    Dir.delete(path)
    File.write(path, "removable again")
    Crystal::Compiler::ReleasePartitionScratch.delete_all
    File.exists?(path).should be_false
  ensure
    Dir.delete(path) if Dir.exists?(path)
    Crystal::Compiler::ReleasePartitionScratch.delete(path)
  end

  describe Crystal::Compiler::CompilationUnit do
    describe "single-file bitcode cleanup" do
      it "keeps the failed raw write diagnostic when the path cannot be removed" do
        with_partition_waves do |_, mod, directory|
          compiler = Crystal::Compiler.new
          compiler.release!
          compiler.memory_budget = Crystal::MemoryBudget.new(1_i64)
          unit = Crystal::Compiler::CompilationUnit.new(compiler, "", mod, directory, true, 2)
          path = File.join(directory, "_main.o3.#{Process.pid}.handoff.bc")
          with_blocked_bitcode_path(path) do
            message = "Could not write release handoff bitcode '#{path}'"
            expect_raises(Crystal::CompilerError, message) do
              unit.compile_release_partitions { fail "expected write failure" }
            end.message.should eq(message)
          end
        end
      end

      it "keeps the original LLVM read error when the raw path cannot be removed" do
        with_partition_waves do |unit, _, directory|
          path = File.join(directory, "failed.handoff.bc")
          with_blocked_bitcode_path(path) do
            # LLVM raises the base Exception with the operating system's text.
            original = expect_raises(Exception, "Is a directory") { LLVM::MemoryBuffer.from_file(path) }
            original.class.should eq(Exception)
            original.message.should eq("Is a directory")
            failure = expect_raises(Exception, "Is a directory") do
              unit.compile_release_partitions(scratch_job(path, [] of String)) { fail "expected read failure" }
            end
            failure.class.should eq(original.class)
            failure.message.should eq(original.message)
          end
        end
      end

      it "keeps the failed spill write diagnostic and releases its context after failure" do
        with_partition_waves do |unit, mod, _|
          path = "#{unit.object_names[1]}.#{Process.pid}.spill.bc"
          with_blocked_bitcode_path(path) do
            unit.check_blocked_spill(mod, path)
            Dir.exists?(path).should be_true
          end
        end
      end
    end
  end
{% end %}
