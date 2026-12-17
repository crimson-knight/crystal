module Crystal
  # The whole-process scheduling target for a compilation. The default
  # is the smallest of 4 GB decimal, three quarters of physical memory
  # and the system limit. `--memory-ceiling` replaces the default policy.
  # A system limit and any requested `--memory-budget` (or the environment
  # value `CRYSTAL_MEMORY_BUDGET`) still bound the result.
  #
  # The compiler's memory peaks during type inference and IR generation
  # (Grant300: 4.65 GB and 5.4 GB with the defaults, notes/peak-4gb.md). A
  # budget changes what the defaults trade for speed:
  #
  # * The garbage collector lets its heap grow as usual while the heap is
  #   small, and collects four times as often once the heap passes
  #   `HEAP_SHARE_PERCENT` of the budget, so the heap stays closer to the
  #   live data (more collection time, a smaller heap).
  # * IR generation collects four times as often for the whole stage: it
  #   allocates mostly short-lived objects, and every collection lets it
  #   reuse memory instead of mapping free blocks again.
  # * At most `RESIDENT_IR_SHARE` of the budget of LLVM IR stays in memory
  #   during IR generation.
  # * The C allocator is asked to hand its free pages back after every
  #   `MALLOC_RELIEF_BYTES` of IR spilled.
  # * The object file workers share the budget less what the compiler
  #   process itself holds in that stage.
  # * A release build runs only as many partitions at a time as fit in
  #   what the compiler does not hold already (see
  #   `Compiler#release_partition_worker_count`).
  #
  # A budget is a ceiling: it never raises a setting given explicitly on
  # the command line.
  struct MemoryBudget
    # The heap size, as a share of the budget, from which the collector
    # collects more often.
    HEAP_SHARE_PERCENT = 70

    # The free-space divisor (see `GCTuning`) once the heap has passed its
    # share of the budget, and during IR generation.
    TIGHT_FREE_SPACE_DIVISOR = 40_u64

    # The share of the budget, in parts, that LLVM IR in memory may take
    # during IR generation, and the bounds of that amount in megabytes.
    RESIDENT_IR_SHARE      = 32
    MINIMUM_RESIDENT_IR_MB = 64

    # What the compiler process holds while the object file workers run.
    OBJECT_STAGE_RESERVE_BYTES = 256_i64 * 1024 * 1024

    # How much estimated IR is spilled between two requests to the C
    # allocator to hand its free pages back (see
    # `ModuleSpill#malloc_relief_bytes`). Grant300 with a 4G budget: the
    # footprint at the end of IR generation 4.61 to 4.50 GB, no processor
    # time measurable.
    MALLOC_RELIEF_BYTES = 64_i64 * 1024 * 1024

    # The smallest budget.
    MINIMUM_BYTES = 256_i64 * 1024 * 1024

    # The public compiler's whole-process target in decimal bytes.
    DEFAULT_CEILING_BYTES       = 4_000_000_000_u32
    PHYSICAL_MEMORY_NUMERATOR   =              3_u8
    PHYSICAL_MEMORY_DENOMINATOR =              4_u8

    # A disabled compiler ceiling leaves independent system and user limits intact.
    UNLIMITED_BYTES = Int64::MAX.to_u64

    getter bytes : Int64

    def initialize(@bytes : Int64)
    end

    # Parses a compiler ceiling. The special value `none` disables automatic sizing.
    def self.parse_ceiling(text : String) : MemoryBudget
      return new(UNLIMITED_BYTES.to_i64) if text.strip.downcase == "none"
      parse(text)
    rescue Error
      raise Error.new("Invalid --memory-ceiling #{text.inspect}. Use none or a size of at least 256M (for example 8G).")
    end

    # Reads a size such as `4G`, `4096M`, `512m` or `4096` (megabytes).
    def self.parse(text : String) : MemoryBudget
      match = text.strip.match(/\A(\d+(?:\.\d+)?)\s*([kKmMgG]?)[bB]?\z/) || raise Error.new("Invalid memory budget: #{text} (for example 4G or 4096M)")
      whole, _, fraction = match[1].partition('.')
      amount = whole.to_u64?
      scale = case match[2].downcase
              when "k" then 1024_u64
              when "g" then 1024_u64 ** 3
              else          1024_u64 ** 2
              end
      raise Error.new("Invalid memory budget: #{text} (too large)") unless amount && amount <= Int64::MAX // scale
      # Right-to-left long multiplication preserves each fractional byte that
      # can carry into the whole part, even at the top of the numeric range.
      carry = 0_u64
      index = fraction.bytesize
      while index > 0
        index -= 1
        carry = ((fraction.byte_at(index) - 48).to_u64 * scale + carry) // 10
      end
      total = amount * scale + carry
      raise Error.new("Invalid memory budget: #{text} (too large)") if total >= UNLIMITED_BYTES
      bytes = total.to_i64
      raise Error.new("Invalid memory budget: #{text} (at least 256M)") if bytes < MINIMUM_BYTES
      new(bytes)
    end

    # The budget a memory limit that the system sets on this process gives:
    # on Linux the limit of its control group (see `.cgroup_limit_bytes`)
    # and its address-space and data limits (`ulimit -v`, `ulimit -d`). See
    # `.from_limits`.
    def self.from_system_limit : MemoryBudget?
      {% if flag?(:linux) %}
        cgroup_text = begin
          File.read("/proc/self/cgroup")
        rescue File::Error
          nil
        end
        from_limits(cgroup_text, "/sys/fs/cgroup",
          resource_limit(LibC::RLIMIT_AS), resource_limit(LibC::RLIMIT_DATA),
          CodegenWorkerPool.physical_memory_bytes)
      {% else %}
        nil
      {% end %}
    end

    # The budget the smallest of these limits gives, when it is smaller than
    # *physical_memory_bytes*: the control-group limit found from
    # *cgroup_text* (the text of `/proc/self/cgroup`) under *cgroup_root*
    # (see `.cgroup_limit_bytes`), and the address-space and data limits
    # (`RLIM_INFINITY` is no limit). A limit below `MINIMUM_BYTES` gives
    # the smallest budget. `nil` when no limit is set, or the smallest is at
    # least the machine's memory (as cgroup v1's "unlimited" value is).
    def self.from_limits(cgroup_text : String?, cgroup_root : String,
                         address_space_limit : UInt64?, data_limit : UInt64?,
                         physical_memory_bytes : Int64?) : MemoryBudget?
      list_of_limits = [cgroup_limit_bytes(cgroup_text, cgroup_root), rlimit_bytes(address_space_limit), rlimit_bytes(data_limit)].compact
      limit_bytes = list_of_limits.min?
      return unless limit_bytes
      return if physical_memory_bytes && limit_bytes >= physical_memory_bytes

      new({limit_bytes, MINIMUM_BYTES}.max)
    end

    # The smallest memory limit of the control group that *cgroup_text*
    # (the text of `/proc/self/cgroup`) names, and of every group above it,
    # read from the hierarchy under *cgroup_root*: a parent's limit binds
    # the process too, even when its own group says `max`. Version 2 (the
    # `0::` line) counts `memory.max` and also `memory.high`, above which
    # the kernel throttles the group and reclaims its memory, so a build
    # that goes past it slows to a crawl; version 1 (a line whose
    # controllers include `memory`) counts `memory.limit_in_bytes`. Without
    # *cgroup_text*, the files at the root of both hierarchies count. A
    # missing file, `max` and a malformed line are no limit.
    def self.cgroup_limit_bytes(cgroup_text : String?, cgroup_root : String) : Int64?
      list_of_paths = [] of String
      if cgroup_text
        cgroup_text.each_line do |line|
          fields = line.strip.split(':', 3)
          next unless fields.size == 3

          hierarchy, controllers, group = fields
          if hierarchy == "0" && controllers.empty?
            ControlGroup.each_group_up_to_root(cgroup_root, group) do |directory|
              list_of_paths << File.join(directory, "memory.max") << File.join(directory, "memory.high")
            end
          elsif controllers.split(',').includes?("memory")
            ControlGroup.each_group_up_to_root(File.join(cgroup_root, "memory"), group) do |directory|
              list_of_paths << File.join(directory, "memory.limit_in_bytes")
            end
          end
        end
      else
        list_of_paths << File.join(cgroup_root, "memory.max") << File.join(cgroup_root, "memory.high")
        list_of_paths << File.join(cgroup_root, "memory", "memory.limit_in_bytes")
      end
      list_of_paths.compact_map { |path| ControlGroup.read_limit_file(path).try(&.to_i64?) }.min?
    end

    # *limit* in bytes, `nil` when there is none or it is `RLIM_INFINITY`.
    private def self.rlimit_bytes(limit : UInt64?) : Int64?
      return unless limit
      return if limit > Int64::MAX.to_u64

      limit.to_i64
    end

    {% if flag?(:linux) %}
      # The soft limit of *resource* (see `getrlimit`), `nil` when it cannot
      # be read.
      private def self.resource_limit(resource : Int32) : UInt64?
        return unless LibC.getrlimit(resource, out limit) == 0

        limit.rlim_cur.to_u64
      end
    {% end %}

    def megabytes : Int64
      @bytes // (1024 * 1024)
    end

    # The heap size from which the collector collects more often.
    def tight_heap_bytes : Int64
      (@bytes // 100) * HEAP_SHARE_PERCENT + (@bytes % 100) * HEAP_SHARE_PERCENT // 100
    end

    def resident_ir_megabytes : Int32
      (megabytes // RESIDENT_IR_SHARE).clamp(MINIMUM_RESIDENT_IR_MB.to_i64, Compiler::DEFAULT_RESIDENT_IR_MEGABYTES.to_i64).to_i32
    end

    def malloc_relief_bytes : Int64
      MALLOC_RELIEF_BYTES
    end

    def object_stage_bytes : Int64
      {@bytes - OBJECT_STAGE_RESERVE_BYTES, @bytes // 2}.max
    end

    # Returns the uncapped target. A downstream build can override this one
    # method to size the target for the host. Keep the result below
    # UNLIMITED_BYTES, which is reserved for an explicit --memory-ceiling none.
    def self.default_ceiling_target_bytes : UInt64
      DEFAULT_CEILING_BYTES.to_u64
    end

    # Normalizes a signed reading from the legacy OS probe before it enters
    # the unsigned ceiling calculation. Nonpositive means unknown.
    def self.physical_memory_reading(reading : Int64? = CodegenWorkerPool.physical_memory_bytes) : UInt64?
      reading.to_u64 if reading && reading > 0
    end

    # Bounds the target by three quarters of physical RAM and the system
    # limit, with a floor of MINIMUM_BYTES.
    def self.default_ceiling(physical_memory_bytes : UInt64? = physical_memory_reading,
                             system_limit : MemoryBudget? = from_system_limit) : MemoryBudget
      new(default_ceiling_bytes(physical_memory_bytes, system_limit).to_i64)
    end

    # Returns the same floored target for callers that work in bytes.
    def self.default_ceiling_bytes(physical_memory_bytes : UInt64? = physical_memory_reading,
                                   system_limit : MemoryBudget? = from_system_limit) : UInt64
      target = default_ceiling_target_bytes
      raise Error.new("Default memory ceiling must be below #{UNLIMITED_BYTES} bytes") if target >= UNLIMITED_BYTES
      ceiling_bytes = target
      if physical_memory_bytes && physical_memory_bytes > 0
        physical_share = (physical_memory_bytes // PHYSICAL_MEMORY_DENOMINATOR) * PHYSICAL_MEMORY_NUMERATOR
        ceiling_bytes = Math.min(ceiling_bytes, physical_share)
      end
      ceiling_bytes = Math.min(ceiling_bytes, system_limit.bytes.clamp(0_i64..).to_u64) if system_limit
      Math.max(ceiling_bytes, MINIMUM_BYTES.to_u64)
    end

    # Replaces automatic sizing with the explicit ceiling, then honors the
    # smaller of that value, the system limit and any legacy budget.
    def self.for_command(requested : MemoryBudget? = nil,
                         physical_memory_bytes : UInt64? = physical_memory_reading,
                         system_limit : MemoryBudget? = from_system_limit,
                         *, ceiling : MemoryBudget? = nil) : MemoryBudget
      limit = ceiling || default_ceiling(physical_memory_bytes, nil)
      limit = system_limit if system_limit && system_limit.bytes < limit.bytes
      limit = requested if requested && requested.bytes < limit.bytes
      new(Math.max(limit.bytes, MINIMUM_BYTES))
    end

    # Lowers the settings of *compiler* that are above what this budget
    # allows, and tells the collector about the budget. When an unflagged
    # build has the full target, it keeps the default 256 MiB resident-IR spill
    # threshold and small builds keep the front-end allocation floor while
    # their heap remains below `#tight_heap_bytes`.
    def apply(compiler : Compiler, *, explicit : Bool = true) : Nil
      compiler.memory_budget = self
      compiler.memory_budget_explicit = explicit
      return if @bytes == UNLIMITED_BYTES
      keeps_unflagged_defaults = !explicit && @bytes >= MemoryBudget.default_ceiling_target_bytes
      unless keeps_unflagged_defaults
        if compiler.resident_ir_megabytes <= 0 || compiler.resident_ir_megabytes > resident_ir_megabytes
          compiler.resident_ir_megabytes = resident_ir_megabytes
        end
      end
      worker_bytes = compiler.codegen_worker_memory_budget_bytes
      if worker_bytes.nil? || worker_bytes > object_stage_bytes
        compiler.codegen_worker_memory_budget_bytes = object_stage_bytes
      end
      GCTuning.tighten_above(tight_heap_bytes, TIGHT_FREE_SPACE_DIVISOR, keeps_front_end_floor: keeps_unflagged_defaults)
    end
  end
end
