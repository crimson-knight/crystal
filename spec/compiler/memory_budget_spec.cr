require "../spec_helper"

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

describe Crystal::MemoryBudget do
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

  it "runs as many release partitions at a time as fit in the budget, and at least one" do
    megabyte = 1024_i64 * 1024
    compiler = Crystal::Compiler.new
    compiler.n_threads = 8
    compiler.memory_budget = Crystal::MemoryBudget.parse("64G")
    compiler.release_partition_worker_count(8, 8 * megabyte, 1024 * megabyte).should eq(8)

    # The thread limit bounds how many run at once, whatever fits in memory.
    compiler.n_threads = 3
    compiler.release_partition_worker_count(8, 8 * megabyte, 1024 * megabyte).should eq(3)
    compiler.release_partition_worker_count(2, 8 * megabyte, 1024 * megabyte).should eq(2)
    compiler.n_threads = 8

    # More partitions than the machine's fast cores less its reserve run
    # that many at a time, however much memory there is.
    compiler.n_threads = 64
    compiler.release_partition_worker_count(64, 8 * megabyte, 1024 * megabyte).should eq({64, Crystal::MachineCores.detect.release_partition_concurrency}.min)
    compiler.n_threads = 8

    # 8 partitions of 2 MB of bitcode each: all of them held, and 3 at work.
    held = 8 * 2 * Crystal::Compiler::RELEASE_PARTITION_HELD_BYTES_PER_BITCODE_BYTE
    working = 16 + 2 * Crystal::Compiler::RELEASE_PARTITION_WORKING_BYTES_PER_BITCODE_BYTE
    compiler.memory_budget = Crystal::MemoryBudget.new((1024 + held + 3 * working) * megabyte)
    compiler.release_partition_worker_count(8, 16 * megabyte, 1024 * megabyte).should eq(3)

    compiler.memory_budget = Crystal::MemoryBudget.parse("256M")
    compiler.release_partition_worker_count(8, 1024 * megabyte, 200 * megabyte).should eq(1)

    compiler.release_partition_workers = 3
    compiler.release_partition_worker_count(8, 1024 * megabyte, 200 * megabyte).should eq(3)
    compiler.release_partition_worker_count(2, 1024 * megabyte, 200 * megabyte).should eq(2)
  end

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
