require "../spec_helper"

# Writes each `path => text` of *files* under *root*.
private def write_system_files(root : String, files : Hash(String, String)) : Nil
  files.each do |path, text|
    full_path = File.join(root, path)
    Dir.mkdir_p(File.dirname(full_path))
    File.write(full_path, "#{text}\n")
  end
end

# The device files of a Linux machine with CPUs 0 to *cpu_count* - 1, each
# on the core the block names for it (its `thread_siblings_list`: CPUs that
# share a core are hyperthreads).
private def cpu_topology_files(cpu_count : Int32, & : Int32 -> String) : Hash(String, String)
  files = {} of String => String
  cpu_count.times do |cpu_id|
    files["devices/system/cpu/cpu#{cpu_id}/topology/thread_siblings_list"] = yield cpu_id
  end
  files["devices/system/cpu/online"] = "0-#{cpu_count - 1}"
  files
end

describe Crystal::MachineCores do
  describe ".detect" do
    it "counts the cores of the machine that runs the spec" do
      machine_cores = Crystal::MachineCores.detect
      machine_cores.core_count.should be >= 1
      machine_cores.fast_core_count.should be >= 1
      machine_cores.fast_core_count.should be <= machine_cores.core_count
      machine_cores.core_count.should be <= System.cpu_count
    end
  end

  describe ".from_readings" do
    it "takes every core of the machine when nothing limits the process" do
      cores = Crystal::MachineCores.from_readings(host_core_count: 24, usable_core_count: -1, cpu_limit: nil, host_fast_core_count: 16)
      cores.core_count.should eq(24)
      cores.fast_core_count.should eq(16)
      cores.release_unit_count.should eq(16)
    end

    it "takes only the CPUs of the process's affinity mask (taskset, docker --cpuset-cpus)" do
      # A 64-CPU host whose process may run on 4 of them.
      cores = Crystal::MachineCores.from_readings(host_core_count: 64, usable_core_count: 4, cpu_limit: nil, host_fast_core_count: nil)
      cores.core_count.should eq(4)
      cores.fast_core_count.should eq(4)
      cores.release_unit_count.should eq(8)

      # An affinity mask larger than the host's online count changes nothing.
      Crystal::MachineCores.from_readings(host_core_count: 8, usable_core_count: 64, cpu_limit: nil, host_fast_core_count: nil).core_count.should eq(8)
    end

    it "takes only the CPUs of the control group's quota (docker --cpus, a Kubernetes limit)" do
      cores = Crystal::MachineCores.from_readings(host_core_count: 64, usable_core_count: 64, cpu_limit: 4, host_fast_core_count: nil)
      cores.core_count.should eq(4)
      cores.release_unit_count.should eq(8)

      # Affinity and quota together: the smaller binds.
      Crystal::MachineCores.from_readings(host_core_count: 64, usable_core_count: 12, cpu_limit: 20, host_fast_core_count: nil).core_count.should eq(12)
      Crystal::MachineCores.from_readings(host_core_count: 64, usable_core_count: 32, cpu_limit: 20, host_fast_core_count: nil).core_count.should eq(20)
    end

    it "shrinks the fast count in proportion to the CPUs the process may use" do
      # 16 physical cores, 32 hyperthreads; the process may use 20 of them.
      cores = Crystal::MachineCores.from_readings(host_core_count: 32, usable_core_count: 20, cpu_limit: nil, host_fast_core_count: 16)
      cores.core_count.should eq(20)
      cores.fast_core_count.should eq(10)
      cores.release_unit_count.should eq(8)

      # The whole machine: 16 physical cores give 16 partitions.
      Crystal::MachineCores.from_readings(host_core_count: 32, usable_core_count: 32, cpu_limit: nil, host_fast_core_count: 16).release_unit_count.should eq(16)
    end

    it "counts every core as fast where the system does not report the fast ones, and at least one of each" do
      cores = Crystal::MachineCores.from_readings(host_core_count: 18, usable_core_count: -1, cpu_limit: nil, host_fast_core_count: nil)
      cores.fast_core_count.should eq(18)

      cores = Crystal::MachineCores.from_readings(host_core_count: 0, usable_core_count: -1, cpu_limit: nil, host_fast_core_count: 0)
      cores.core_count.should eq(1)
      cores.fast_core_count.should eq(1)
    end
  end

  describe ".cgroup_cpu_limit" do
    it "reads a version 2 quota as whole CPUs, rounded down and at least 1, and none for max" do
      with_tempfile("cgroup_cpu_v2") do |root|
        write_system_files(root, {"docker/abc/cpu.max" => "450000 100000"})
        Crystal::MachineCores.cgroup_cpu_limit("0::/docker/abc\n", root).should eq(4)

        write_system_files(root, {"docker/abc/cpu.max" => "50000 100000"})
        Crystal::MachineCores.cgroup_cpu_limit("0::/docker/abc\n", root).should eq(1)

        write_system_files(root, {"docker/abc/cpu.max" => "max 100000"})
        Crystal::MachineCores.cgroup_cpu_limit("0::/docker/abc\n", root).should be_nil
      end
    end

    it "takes the smallest quota of the group and the groups above it" do
      with_tempfile("cgroup_cpu_v2_parent") do |root|
        write_system_files(root, {"kubepods.slice/cpu.max" => "300000 100000", "kubepods.slice/pod/cpu.max" => "max 100000"})
        Crystal::MachineCores.cgroup_cpu_limit("0::/kubepods.slice/pod\n", root).should eq(3)
      end
    end

    it "reads a version 1 quota over its period, and none for -1" do
      with_tempfile("cgroup_cpu_v1") do |root|
        write_system_files(root, {"cpu/job/cpu.cfs_quota_us" => "200000", "cpu/job/cpu.cfs_period_us" => "100000"})
        Crystal::MachineCores.cgroup_cpu_limit("4:cpu,cpuacct:/job\n", root).should eq(2)
        Crystal::MachineCores.cgroup_cpu_limit("9:memory:/job\n", root).should be_nil

        write_system_files(root, {"cpu/job/cpu.cfs_quota_us" => "-1"})
        Crystal::MachineCores.cgroup_cpu_limit("4:cpu,cpuacct:/job\n", root).should be_nil
      end
    end

    it "reads the root of the hierarchy without the group's name, and no quota from missing files" do
      with_tempfile("cgroup_cpu_root") do |root|
        Crystal::MachineCores.cgroup_cpu_limit(nil, root).should be_nil
        write_system_files(root, {"cpu.max" => "800000 100000"})
        Crystal::MachineCores.cgroup_cpu_limit(nil, root).should eq(8)
      end
    end
  end

  describe ".physical_performance_core_count" do
    it "counts the hyperthreads of one core once" do
      with_tempfile("sysfs_smt") do |root|
        # 8 cores with 2 threads each: CPU n and n + 8 share a core.
        write_system_files(root, cpu_topology_files(16) { |cpu_id| "#{cpu_id % 8},#{cpu_id % 8 + 8}" })
        Crystal::MachineCores.physical_performance_core_count(root).should eq(8)
      end
    end

    it "counts the performance cores of an Intel hybrid processor" do
      with_tempfile("sysfs_hybrid") do |root|
        # 8 performance cores with 2 threads each (CPUs 0-15) and 16
        # efficiency cores (CPUs 16-31).
        files = cpu_topology_files(32) { |cpu_id| cpu_id < 16 ? "#{cpu_id // 2 * 2}-#{cpu_id // 2 * 2 + 1}" : cpu_id.to_s }
        files["devices/cpu_core/cpus"] = "0-15"
        files["devices/cpu_atom/cpus"] = "16-31"
        write_system_files(root, files)
        Crystal::MachineCores.physical_performance_core_count(root).should eq(8)
      end
    end

    it "counts the cores of the highest capacity on Arm big.LITTLE" do
      with_tempfile("sysfs_big_little") do |root|
        files = cpu_topology_files(8) { |cpu_id| cpu_id.to_s }
        8.times { |cpu_id| files["devices/system/cpu/cpu#{cpu_id}/cpu_capacity"] = cpu_id < 4 ? "1024" : "446" }
        write_system_files(root, files)
        Crystal::MachineCores.physical_performance_core_count(root).should eq(4)
      end
    end

    it "counts every core when the cores are of one kind, and skips offline CPUs" do
      with_tempfile("sysfs_uniform") do |root|
        files = cpu_topology_files(6) { |cpu_id| cpu_id.to_s }
        6.times { |cpu_id| files["devices/system/cpu/cpu#{cpu_id}/cpu_capacity"] = "1024" }
        # An offline CPU has no topology folder.
        files["devices/system/cpu/cpu6/online"] = "0"
        write_system_files(root, files)
        Crystal::MachineCores.physical_performance_core_count(root).should eq(6)
      end
    end

    it "reports nothing where the system does not describe its CPUs" do
      with_tempfile("sysfs_missing") do |root|
        Crystal::MachineCores.physical_performance_core_count(root).should be_nil
        Dir.mkdir_p(File.join(root, "devices", "system", "cpu", "cpu0"))
        Crystal::MachineCores.physical_performance_core_count(root).should be_nil
      end
    end
  end

  describe ".cpu_ids_in_list" do
    it "reads ranges and single ids" do
      Crystal::MachineCores.cpu_ids_in_list("0-3,8,10-11\n").should eq(Set{0, 1, 2, 3, 8, 10, 11})
      Crystal::MachineCores.cpu_ids_in_list("").should be_empty
    end
  end

  describe "#reserved_core_count" do
    it "leaves one of every eight cores free" do
      Crystal::MachineCores.new(fast_core_count: 4, core_count: 10).reserved_core_count.should eq(1)
      Crystal::MachineCores.new(fast_core_count: 16, core_count: 24).reserved_core_count.should eq(3)
      Crystal::MachineCores.new(fast_core_count: 1, core_count: 1).reserved_core_count.should eq(0)
    end
  end

  describe "#release_unit_count" do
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

    it "keeps 8 partitions under a thread limit below 16" do
      studio = Crystal::MachineCores.new(fast_core_count: 16, core_count: 24)
      studio.release_unit_count(thread_limit: 24).should eq(16)
      studio.release_unit_count(thread_limit: 16).should eq(16)
      studio.release_unit_count(thread_limit: 15).should eq(8)
      studio.release_unit_count(thread_limit: 4).should eq(8)
    end
  end
end

describe "Compiler.thread_limit_from?" do
  it "reads a thread limit of at least one, as --threads and CRYSTAL_BUILD_THREADS give it" do
    Crystal::Compiler.thread_limit_from?("6").should eq(6)
    Crystal::Compiler.thread_limit_from?(" 1 ").should eq(1)
    Crystal::Compiler.thread_limit_from?("0").should be_nil
    Crystal::Compiler.thread_limit_from?("-2").should be_nil
    Crystal::Compiler.thread_limit_from?("many").should be_nil
    Crystal::Compiler.thread_limit_from?("4x").should be_nil
    Crystal::Compiler.thread_limit_from?("").should be_nil
  end
end
