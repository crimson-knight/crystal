module Crystal
  # The processor cores of the machine the compiler runs on, as far as the
  # system tells them apart, and how a release build is split and run on
  # such a machine (see `Compiler#release_units`).
  #
  # A release build optimizes its partitions at the same time, one core
  # each, so the number of partitions decides how many cores the build can
  # fill. On a machine with fast and slow cores (Apple silicon's
  # performance and efficiency cores) a partition on a slow core takes about
  # twice as long and the build waits for it, so both numbers follow the
  # fast cores.
  #
  # The count of partitions is one of two, because the program a build
  # produces depends on it: what is inlined across partitions does, and a
  # measured server answered 10% fewer requests built in 12 partitions than
  # in 8 or in 16. Two counts keep the programs that machines build apart
  # to two shapes, each measured.
  struct MachineCores
    # The partitions of a release build on a machine with fewer than
    # `FAST_CORES_FOR_MORE_RELEASE_UNITS` fast cores: the count every machine
    # used before the count followed the machine. It is also the fewest
    # partitions that run at the same time by default, so such a machine
    # builds as it did.
    RELEASE_UNITS = 8

    # The partitions of a release build on a machine with at least
    # `FAST_CORES_FOR_MORE_RELEASE_UNITS` fast cores. Every partition holds
    # copies of the small functions it calls in the others, so the program
    # grows with the count (5% from 8 to 16), and a build gains no time past
    # 16 (measured on 16 fast cores).
    MORE_RELEASE_UNITS = 16

    # The fast cores from which a release build is split into
    # `MORE_RELEASE_UNITS` partitions.
    FAST_CORES_FOR_MORE_RELEASE_UNITS = 12

    # Of every this many fast cores, one is left to the rest of the machine
    # (see `#reserved_core_count`).
    FAST_CORES_PER_RESERVED_CORE = 8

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

    # The fast cores a build leaves to the person at the machine and to
    # whatever else runs on it: one of every
    # `FAST_CORES_PER_RESERVED_CORE`, none on a machine with fewer.
    def reserved_core_count : Int32
      @fast_core_count // FAST_CORES_PER_RESERVED_CORE
    end

    # The fast cores a build fills by default.
    def usable_fast_core_count : Int32
      (@fast_core_count - reserved_core_count).clamp(1..)
    end

    # The number of partitions of a release build on this machine when
    # `--release-units` does not give one.
    def release_unit_count : Int32
      @fast_core_count >= FAST_CORES_FOR_MORE_RELEASE_UNITS ? MORE_RELEASE_UNITS : RELEASE_UNITS
    end

    # The most release partitions that are optimized at the same time by
    # default: the fast cores less the reserve, and at least `RELEASE_UNITS`.
    def release_partition_concurrency : Int32
      {usable_fast_core_count, RELEASE_UNITS}.max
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
