require "../spec_helper"

describe Crystal::MachineCores do
  it "counts this machine's cores" do
    machine_cores = Crystal::MachineCores.detect
    machine_cores.core_count.should be >= 1
    machine_cores.fast_core_count.should be >= 1
    machine_cores.fast_core_count.should be <= machine_cores.core_count
  end

  it "leaves one of every eight cores free" do
    Crystal::MachineCores.new(fast_core_count: 4, core_count: 10).reserved_core_count.should eq(1)
    Crystal::MachineCores.new(fast_core_count: 16, core_count: 24).reserved_core_count.should eq(3)
    Crystal::MachineCores.new(fast_core_count: 1, core_count: 1).reserved_core_count.should eq(0)
  end

  it "splits a release build into 8 partitions, or 16 when each gets a fast core and the reserve stays free" do
    # An M4 Mac mini (4 fast and 6 slow cores) builds as every machine did.
    Crystal::MachineCores.new(fast_core_count: 4, core_count: 10).release_unit_count.should eq(8)
    # An M1 Max (8 fast, 2 slow).
    Crystal::MachineCores.new(fast_core_count: 8, core_count: 10).release_unit_count.should eq(8)
    Crystal::MachineCores.new(fast_core_count: 12, core_count: 16).release_unit_count.should eq(8)
    # An M2 Ultra (16 fast, 8 slow): 16 partitions, 8 cores free.
    Crystal::MachineCores.new(fast_core_count: 16, core_count: 24).release_unit_count.should eq(16)
    # 16 cores of one kind: 16 partitions would leave none free.
    Crystal::MachineCores.new(fast_core_count: 16, core_count: 16).release_unit_count.should eq(8)
    Crystal::MachineCores.new(fast_core_count: 18, core_count: 18).release_unit_count.should eq(16)
    Crystal::MachineCores.new(fast_core_count: 64, core_count: 64).release_unit_count.should eq(16)
    Crystal::MachineCores.new(fast_core_count: 1, core_count: 1).release_unit_count.should eq(8)
  end

  it "reads a thread limit of at least one from CRYSTAL_BUILD_THREADS" do
    Crystal::Compiler.thread_limit_from?("6").should eq(6)
    Crystal::Compiler.thread_limit_from?(" 1 ").should eq(1)
    Crystal::Compiler.thread_limit_from?("0").should be_nil
    Crystal::Compiler.thread_limit_from?("-2").should be_nil
    Crystal::Compiler.thread_limit_from?("many").should be_nil
  end
end
