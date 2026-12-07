module Crystal
  # The processor cores the compiler may use, as far as the system tells
  # them apart, and how many partitions a release build is split into with
  # such cores (see `Compiler#release_units`).
  #
  # A release build optimizes its partitions at the same time, one core
  # each, so the number of partitions decides how many cores the build
  # fills. On a machine with fast and slow cores (Apple silicon's
  # performance and efficiency cores) a partition on a slow core takes about
  # twice as long and the build waits for it, so the count follows the fast
  # cores.
  #
  # The count is one of two, because the program a build produces depends
  # on it: what is inlined across partitions does. On one measured program
  # (a server application, the only one whose speed was measured at every
  # count), 12 partitions answered 9% fewer requests than 8, 10, 14 or 16,
  # twice; why 12 is slower has not been found. Two counts keep the programs
  # that machines build to two shapes, each measured on that program. All
  # the partitions of a build run at the same time when memory allows, so
  # the count is also what keeps cores free: 16 partitions run 14 at a time
  # gained less than half of what 16 at once gained over 8, because every
  # partition waits for the last one to be optimized.
  #
  # How the cores are counted:
  #
  # * `#core_count` is the logical CPUs the compiler may use: the machine's,
  #   bounded on Linux by the CPU affinity of the process (`taskset`,
  #   `docker --cpuset-cpus`; the count `Crystal::System.effective_cpu_count`
  #   gives, which also sizes the scheduler's threads) and by the CPU quota
  #   of its control group (`docker --cpus`, a Kubernetes CPU limit; see
  #   `.cgroup_cpu_limit`), rounded down and at least 1.
  # * `#fast_core_count` is, on macOS, the performance cores
  #   (`hw.perflevel0.logicalcpu`). On Linux it is the physical cores of the
  #   fastest kind: the performance cores of an Intel hybrid processor
  #   (`/sys/devices/cpu_core/cpus`) or the biggest cores of an Arm
  #   big.LITTLE one (the highest `cpu_capacity`), every core otherwise, with
  #   the hyperthreads of a core counted once (see
  #   `.physical_performance_core_count`). When the process may use only
  #   some of the machine's CPUs, the fast count shrinks in the same
  #   proportion. Where the system describes none of this, every core the
  #   compiler may use counts as fast.
  struct MachineCores
    # The partitions of a release build on most machines: the count every
    # machine used before the count followed the machine, and the count a
    # published build gives (see the Makefile's `release_units`).
    RELEASE_UNITS = 8

    # The partitions of a release build on a machine with at least this
    # many fast cores, when the build leaves `#reserved_core_count` cores
    # free and may run this many threads. Every partition holds copies of
    # the small functions it calls in the others, so the program grows with
    # the count (5% from 8 to 16), and a build gains no time past 16
    # (measured on 16 fast cores).
    MORE_RELEASE_UNITS = 16

    # Of every this many cores, one is left to the rest of the machine
    # (see `#reserved_core_count`).
    CORES_PER_RESERVED_CORE = 8

    # The cores of the fastest kind that the compiler may use (see the
    # type's documentation).
    getter fast_core_count : Int32

    # The logical CPUs, of every kind, that the compiler may use.
    getter core_count : Int32

    def initialize(@fast_core_count : Int32, @core_count : Int32)
    end

    # The cores this process may use, read from the system (see
    # `.from_readings`).
    def self.detect : MachineCores
      {% if flag?(:linux) %}
        cgroup_text = begin
          File.read("/proc/self/cgroup")
        rescue File::Error
          nil
        end
        from_readings(
          host_core_count: System.cpu_count.to_i32,
          usable_core_count: Crystal::System.effective_cpu_count.to_i32,
          cpu_limit: cgroup_cpu_limit(cgroup_text, "/sys/fs/cgroup"),
          host_fast_core_count: physical_performance_core_count("/sys"))
      {% else %}
        from_readings(
          host_core_count: System.cpu_count.to_i32,
          usable_core_count: Crystal::System.effective_cpu_count.to_i32,
          cpu_limit: nil,
          host_fast_core_count: performance_core_count_of_this_mac)
      {% end %}
    end

    # The cores a process may use, from what the system reports:
    # *host_core_count* logical CPUs on the machine, *usable_core_count*
    # of them in the process's CPU affinity (0 or less when unknown),
    # *cpu_limit* CPUs of quota (`nil` when none), and *host_fast_core_count*
    # fast cores on the whole machine (`nil` when the system does not tell
    # kinds apart). The fast count shrinks in proportion when the process
    # may use fewer CPUs than the machine has.
    def self.from_readings(host_core_count : Int32, usable_core_count : Int32, cpu_limit : Int32?, host_fast_core_count : Int32?) : MachineCores
      host_core_count = host_core_count.clamp(1..)
      core_count = host_core_count
      core_count = {core_count, usable_core_count}.min if usable_core_count > 0
      core_count = {core_count, cpu_limit}.min if cpu_limit
      core_count = core_count.clamp(1..)

      fast_core_count = if host_fast_core_count
                          (host_fast_core_count.to_i64 * core_count // host_core_count).to_i32
                        else
                          core_count
                        end
      new(fast_core_count.clamp(1..core_count), core_count)
    end

    # The cores, of any kind, that a release build with the default count
    # leaves to the person at the machine and to whatever else runs on it:
    # one of every `CORES_PER_RESERVED_CORE`.
    def reserved_core_count : Int32
      @core_count // CORES_PER_RESERVED_CORE
    end

    # The number of partitions of a release build with these cores when
    # `--release-units` does not give one: `MORE_RELEASE_UNITS` when each
    # gets a fast core, the reserve stays free and *thread_limit* (see
    # `Compiler#n_threads`) lets them all run at once; `RELEASE_UNITS`
    # otherwise.
    def release_unit_count(thread_limit : Int32 = Int32::MAX) : Int32
      if @fast_core_count >= MORE_RELEASE_UNITS &&
         @core_count - MORE_RELEASE_UNITS >= reserved_core_count &&
         thread_limit >= MORE_RELEASE_UNITS
        MORE_RELEASE_UNITS
      else
        RELEASE_UNITS
      end
    end

    # The whole CPUs of quota that the control group named in *cgroup_text*
    # (the text of `/proc/self/cgroup`), or any group above it, grants under
    # *cgroup_root*: the smallest, rounded down and at least 1. Version 2
    # (the `0::` line) reads `cpu.max` (`max` is no quota); version 1 (a line
    # whose controllers include `cpu`) reads `cpu.cfs_quota_us` (-1 is no
    # quota) over `cpu.cfs_period_us`. Without *cgroup_text*, the files at
    # the root of both hierarchies count. `nil` when no quota is set.
    def self.cgroup_cpu_limit(cgroup_text : String?, cgroup_root : String) : Int32?
      list_of_limits = [] of Int32
      if cgroup_text
        cgroup_text.each_line do |line|
          fields = line.strip.split(':', 3)
          next unless fields.size == 3

          hierarchy, controllers, group = fields
          if hierarchy == "0" && controllers.empty?
            ControlGroup.each_group_up_to_root(cgroup_root, group) do |directory|
              cpu_limit_of_version_2(directory).try { |limit| list_of_limits << limit }
            end
          elsif controllers.split(',').includes?("cpu")
            ControlGroup.each_group_up_to_root(File.join(cgroup_root, "cpu"), group) do |directory|
              cpu_limit_of_version_1(directory).try { |limit| list_of_limits << limit }
            end
          end
        end
      else
        cpu_limit_of_version_2(cgroup_root).try { |limit| list_of_limits << limit }
        cpu_limit_of_version_1(File.join(cgroup_root, "cpu")).try { |limit| list_of_limits << limit }
      end
      list_of_limits.min?
    end

    # The CPUs of quota in the `cpu.max` file of a version 2 group.
    private def self.cpu_limit_of_version_2(directory : String) : Int32?
      text = ControlGroup.read_limit_file(File.join(directory, "cpu.max"))
      return unless text

      quota_text, _, period_text = text.partition(' ')
      quota = quota_text.to_i64?
      period = period_text.presence.try(&.to_i64?) || 100_000_i64
      cpus_of_quota(quota, period)
    end

    # The CPUs of quota in the `cpu.cfs_quota_us` and `cpu.cfs_period_us`
    # files of a version 1 group.
    private def self.cpu_limit_of_version_1(directory : String) : Int32?
      quota = ControlGroup.read_limit_file(File.join(directory, "cpu.cfs_quota_us")).try(&.to_i64?)
      period = ControlGroup.read_limit_file(File.join(directory, "cpu.cfs_period_us")).try(&.to_i64?)
      return unless period

      cpus_of_quota(quota, period)
    end

    # *quota* microseconds of CPU time per *period* as whole CPUs, rounded
    # down and at least 1; `nil` for no quota (missing or negative).
    private def self.cpus_of_quota(quota : Int64?, period : Int64) : Int32?
      return unless quota && quota > 0 && period > 0

      (quota // period).clamp(1_i64, Int32::MAX.to_i64).to_i32
    end

    # The physical cores of the fastest kind on a Linux machine, read from
    # the system's device tree under *sysfs_root* (`/sys`): the CPUs listed
    # in `devices/cpu_core/cpus` on an Intel hybrid processor, else those
    # with the highest `cpu_capacity` when the CPUs report different ones
    # (Arm big.LITTLE), else every CPU; the CPUs that share a core
    # (`topology/thread_siblings_list`, hyperthreads) count once. Only
    # online CPUs, which have a `topology` folder, count. `nil` when the
    # tree describes no CPU.
    def self.physical_performance_core_count(sysfs_root : String) : Int32?
      cpu_directory = File.join(sysfs_root, "devices", "system", "cpu")
      list_of_cpu_ids = begin
        Dir.children(cpu_directory).compact_map { |name| name.lchop?("cpu").try(&.to_i?) }
      rescue File::Error
        return
      end

      core_of_cpu = {} of Int32 => String
      list_of_cpu_ids.each do |cpu_id|
        siblings = read_device_file(File.join(cpu_directory, "cpu#{cpu_id}", "topology", "thread_siblings_list"))
        core_of_cpu[cpu_id] = siblings if siblings
      end
      return if core_of_cpu.empty?

      fast_cpu_ids = fastest_cpu_ids(sysfs_root, cpu_directory, core_of_cpu.keys)
      core_of_cpu.select { |cpu_id, _| fast_cpu_ids.includes?(cpu_id) }.values.uniq!.size.clamp(1..)
    end

    # Which of *list_of_cpu_ids* are of the fastest kind (see
    # `.physical_performance_core_count`).
    private def self.fastest_cpu_ids(sysfs_root : String, cpu_directory : String, list_of_cpu_ids : Array(Int32)) : Set(Int32)
      if performance_list = read_device_file(File.join(sysfs_root, "devices", "cpu_core", "cpus"))
        performance_cpu_ids = cpu_ids_in_list(performance_list) & list_of_cpu_ids.to_set
        return performance_cpu_ids unless performance_cpu_ids.empty?
      end

      capacity_of_cpu = {} of Int32 => Int32
      list_of_cpu_ids.each do |cpu_id|
        capacity = read_device_file(File.join(cpu_directory, "cpu#{cpu_id}", "cpu_capacity")).try(&.to_i?)
        capacity_of_cpu[cpu_id] = capacity if capacity
      end
      if capacity_of_cpu.size == list_of_cpu_ids.size && capacity_of_cpu.values.uniq.size > 1
        highest_capacity = capacity_of_cpu.values.max
        return capacity_of_cpu.select { |_, capacity| capacity == highest_capacity }.keys.to_set
      end

      list_of_cpu_ids.to_set
    end

    # The CPU ids in a Linux CPU list such as `0-7,16-23`.
    def self.cpu_ids_in_list(text : String) : Set(Int32)
      cpu_ids = Set(Int32).new
      text.split(',') do |range_text|
        first_text, _, last_text = range_text.strip.partition('-')
        first = first_text.to_i?
        last = last_text.empty? ? first : last_text.to_i?
        next unless first && last

        (first..last).each { |cpu_id| cpu_ids << cpu_id }
      end
      cpu_ids
    end

    # The stripped text of the device file at *path*, `nil` when it is
    # missing or empty.
    private def self.read_device_file(path : String) : String?
      File.read(path).strip.presence
    rescue File::Error
      nil
    end

    # The performance cores of this Mac (`hw.perflevel0.logicalcpu`), `nil`
    # where the system does not report them.
    private def self.performance_core_count_of_this_mac : Int32?
      {% if flag?(:darwin) %}
        count = 0_i32
        bytesize = LibC::SizeT.new(sizeof(Int32))
        if CodegenWorkerPool::LibDarwinSysctl.sysctlbyname("hw.perflevel0.logicalcpu", pointerof(count), pointerof(bytesize), nil, 0) == 0 && count > 0
          count
        end
      {% else %}
        nil
      {% end %}
    end
  end
end
