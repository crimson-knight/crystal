module Crystal
  # The processor cores of the machine the compiler runs on, as far as the
  # system tells them apart, and how many partitions a release build is
  # split into on such a machine (see `Compiler#release_units`).
  #
  # A release build optimizes its partitions at the same time, one core
  # each, so the number of partitions decides how many cores the build
  # fills. On a machine with fast and slow cores (Apple silicon's
  # performance and efficiency cores) a partition on a slow core takes about
  # twice as long and the build waits for it, so the count follows the fast
  # cores.
  #
  # The count is one of two, because the program a build produces depends
  # on it: what is inlined across partitions does, and a measured server
  # answered 9% fewer requests built in 12 partitions than in 8, 10, 14 or
  # 16. Two counts keep the programs that machines build to two shapes,
  # each measured. All the partitions of a build run at the same time when
  # memory allows, so the count is also what keeps cores free: 16
  # partitions run 14 at a time gained less than half of what 16 at once
  # gained over 8, because every partition waits for the last one to be
  # optimized.
  struct MachineCores
    # The partitions of a release build on most machines: the count every
    # machine used before the count followed the machine.
    RELEASE_UNITS = 8

    # The partitions of a release build on a machine with at least this
    # many fast cores, when the build leaves `#reserved_core_count` cores
    # free. Every partition holds copies of the small functions it calls in
    # the others, so the program grows with the count (5% from 8 to 16), and
    # a build gains no time past 16 (measured on 16 fast cores).
    MORE_RELEASE_UNITS = 16

    # Of every this many cores, one is left to the rest of the machine
    # (see `#reserved_core_count`).
    CORES_PER_RESERVED_CORE = 8

    # The cores of the fastest kind (the performance cores of Apple
    # silicon); every core, where the system does not tell kinds apart.
    getter fast_core_count : Int32

    # All the cores, of every kind.
    getter core_count : Int32

    def initialize(@fast_core_count : Int32, @core_count : Int32)
    end

    # The cores of this machine. A machine whose cores the system does not
    # describe counts as one whose cores are all of one kind.
    def self.detect : MachineCores
      core_count = System.cpu_count.to_i32.clamp(1..)
      fast_core_count = fast_core_count_of_this_machine || core_count
      new(fast_core_count.clamp(1..core_count), core_count)
    end

    # The cores, of any kind, that a release build with the default count
    # leaves to the person at the machine and to whatever else runs on it:
    # one of every `CORES_PER_RESERVED_CORE`.
    def reserved_core_count : Int32
      @core_count // CORES_PER_RESERVED_CORE
    end

    # The number of partitions of a release build on this machine when
    # `--release-units` does not give one: `MORE_RELEASE_UNITS` when each
    # gets a fast core and the reserve stays free, `RELEASE_UNITS` otherwise.
    def release_unit_count : Int32
      if @fast_core_count >= MORE_RELEASE_UNITS && @core_count - MORE_RELEASE_UNITS >= reserved_core_count
        MORE_RELEASE_UNITS
      else
        RELEASE_UNITS
      end
    end

    private def self.fast_core_count_of_this_machine : Int32?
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
