{% if flag?(:darwin) %}
  # :nodoc:
  lib LibDarwinProcessUsage
    RUSAGE_INFO_V4 = 4

    fun proc_pid_rusage(pid : Int32, flavor : Int32, buffer : Void*) : Int32
  end
{% end %}

{% unless flag?(:gc_none) %}
  lib LibGC
    fun set_free_space_divisor = GC_set_free_space_divisor(value : Word)
    fun get_free_space_divisor = GC_get_free_space_divisor : Word
    fun set_min_bytes_allocd = GC_set_min_bytes_allocd(value : SizeT)
    fun get_min_bytes_allocd = GC_get_min_bytes_allocd : SizeT
    # Above 0 while collection is off (`GC_disable` adds 1, `GC_enable`
    # takes 1). Written directly only with the collector's lock held.
    $dont_gc = GC_dont_gc : Int
    # Called, without the collector's lock, when an allocation fails; returns
    # the memory to use instead, or null.
    fun set_oom_fn = GC_set_oom_fn(handler : SizeT -> Void*)
    fun get_oom_fn = GC_get_oom_fn : SizeT -> Void*
  end
{% end %}

module Crystal
  # How the compiler runs its own garbage collector.
  #
  # The collector lets the heap grow by `heap / free_space_divisor` before it
  # collects again, so a larger divisor keeps the heap closer to the live data
  # and pays for it with more collections. The compiler runs with
  # `FREE_SPACE_DIVISOR`; the collector's own default is 3. Measured on a
  # program whose type inference keeps 3.5 GB (notes/infer-state.md): the
  # heap at the end of type inference is 4.7 GB with 3 and 4.1 GB with 10, in
  # the same wall time, for 60% more CPU time spent by the mark threads. With
  # 16 the wall time rises by a quarter. Environment variables are for
  # measuring the trade:
  #
  # * `CRYSTAL_GC_FREE_SPACE_DIVISOR=N` sets the divisor (3 gives the
  #   collector's default back).
  # * `CRYSTAL_GC_COLLECT_AT_STAGES=1` runs a full collection when a compiler
  #   stage ends.
  # * `CRYSTAL_GC_TRACE=1` prints the collector's numbers to standard error
  #   when a stage ends.
  # * `CRYSTAL_GC_IR_FREE_SPACE_DIVISOR=N` sets the divisor for IR generation
  #   alone (see `with_ir_generation_divisor`).
  # * `CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED=N` sets how much type
  #   inference allocates between two collections, at least (0: no floor; see
  #   `with_front_end_floor`).
  #
  # On wasm32 (the browser frontend) the divisor is 1: the heap may double
  # before the next collection. Measured on the frontend in Chrome for
  # Testing 158, Playwright WebKit 27.2 and Firefox 162 (2026-12-19, fork
  # commit 0ae975203), a type check of 20 Grant models made 7 collections
  # instead of 10 and took 8 to 9% less time than with the collector's 3
  # (2,871 / 2,810 / 3,548 ms against 3,154 / 3,061 / 3,877 ms), in about the
  # same memory; on hello world, 236 / 234 / 304 ms against 295 / 284 / 377.
  # Study W2 found 10 slower than 3 there. A check that may keep the
  # collector off altogether uses `turn_off_collector_until`.
  module GCTuning
    FREE_SPACE_DIVISOR = {% if flag?(:wasm32) %} 1_u64 {% else %} 10_u64 {% end %}

    # The free space divisor `configure_from_env` sets: *env_value* (the
    # value of `CRYSTAL_GC_FREE_SPACE_DIVISOR`) when it is a whole number
    # from 1 to `LibC::SizeT::MAX` (the collector's word: 4,294,967,295 on
    # wasm32), else `FREE_SPACE_DIVISOR`.
    def self.free_space_divisor(env_value : String?) : UInt64
      divisor = env_value.try(&.to_u64?) || 0_u64
      0 < divisor <= LibC::SizeT::MAX ? divisor : FREE_SPACE_DIVISOR
    end

    # The heap size at which a frontend check turns its collector back on
    # (see `turn_off_collector_until`), when the caller names none: 1 GiB.
    #
    # A check of 20 Grant models (2,201 lines plus Grant and the std library,
    # the largest program of study W2) peaked at 914 MiB of wasm memory with
    # the collector off (912 MiB in the study), so it stays under this
    # ceiling with no collection.
    # The ceiling plus the stack and the C allocator stays below the ~1.4 GB
    # at which iOS ends a Safari tab (WebKit bug 256703); iOS 18 and later
    # usually grant a page 1 to 2 GB. A device that cannot (before iOS 18,
    # about 300 MB was reliable, WebKit bug 269777) passes a lower ceiling.
    COLLECTOR_OFF_CEILING_BYTES = 1_073_741_824_u64

    # The ceiling `turn_off_collector_until` was given, while the collector is
    # off; 0 otherwise.
    @@collector_off_ceiling_bytes = 0_u64

    # Whether `turn_off_collector_until` keeps the collector off now.
    def self.collector_off? : Bool
      @@collector_off_ceiling_bytes > 0
    end

    # The ceiling *text* names (the value of the frontend's
    # `--collector-off-below`), checked against the frontend's memory limit
    # *memory_limit_bytes*, if any.
    #
    # Raises `Crystal::Error` naming the flag and the value when *text* is not
    # a whole number of bytes from 1 to `LibC::SizeT::MAX` (4 GiB - 1 on
    # wasm32), or when it is not below the memory limit: with the collector
    # off, the heap would reach the limit before the ceiling. (When the limit
    # refuses the growth that would reach a ceiling just below it, the
    # out-of-memory fallback of `turn_off_collector_until` turns collecting
    # back on.)
    def self.collector_off_ceiling_bytes(text : String, memory_limit_bytes : UInt64?) : UInt64
      ceiling_bytes = text.to_u64?
      unless ceiling_bytes && 0 < ceiling_bytes <= LibC::SizeT::MAX
        raise Error.new("Invalid --collector-off-below: #{text.inspect} (a whole number of bytes from 1 to #{LibC::SizeT::MAX})")
      end
      if memory_limit_bytes && ceiling_bytes >= memory_limit_bytes
        raise Error.new("Invalid --collector-off-below: #{ceiling_bytes} must be below --memory-limit #{memory_limit_bytes}, or the check runs out of memory before it collects")
      end
      ceiling_bytes
    end

    # Turns the collector off until its heap reaches *ceiling_bytes*, for a
    # process that runs one frontend check and ends (the browser frontend).
    # Below the ceiling the check makes no collection, so it never pauses; the
    # heap growth that reaches the ceiling turns the collector back on, with
    # the divisor in effect, and the check goes on collecting instead of
    # running out of memory. When the heap cannot grow at all (a memory limit
    # or the host refuses it) an allocation fails before the ceiling is
    # reached; the out-of-memory fallback (`out_of_memory`) then turns
    # collecting back on and allocates again. Leaves the collector on when the
    # heap is already at the ceiling, and does nothing while it is off.
    #
    # Measured on 20 Grant models (2026-12-19, fork commit 0ae975203), the
    # collector off made the check 1,870 / 2,013 / 2,420 ms in Chrome,
    # WebKit and Firefox, against 3,154 / 3,061 / 3,877 ms collecting with
    # the collector's divisor of 3, for 914 MiB of wasm memory instead of 857.
    def self.turn_off_collector_until(ceiling_bytes : UInt64) : Nil
      {% unless flag?(:gc_none) %}
        return if collector_off? || full_heap_bytes >= ceiling_bytes

        @@collector_off_ceiling_bytes = ceiling_bytes
        LibGC.set_on_heap_resize ->(heap_size : LibGC::Word) { GCTuning.heap_resized(heap_size.to_u64) }
        unless @@has_out_of_memory_fallback
          @@has_out_of_memory_fallback = true
          @@previous_out_of_memory_handler = LibGC.get_oom_fn
          LibGC.set_oom_fn ->(size : LibC::SizeT) { GCTuning.out_of_memory(size) }
        end
        GC.disable
      {% end %}
    end

    # Whether `turn_off_collector_until` installed `out_of_memory` as the
    # collector's out-of-memory handler (once per process).
    @@has_out_of_memory_fallback = false

    # The out-of-memory handler `out_of_memory` hands a failure on to.
    @@previous_out_of_memory_handler : (LibC::SizeT -> Void*)? = nil

    # Called by the collector, without its lock, when an allocation of *size*
    # bytes fails. While `turn_off_collector_until` keeps the collector off,
    # turns collecting back on and allocates again (an atomic request gets
    # scanned memory, which is safe). Otherwise, or when that allocation
    # fails too, hands the failure to the handler that was installed before
    # (the frontend's memory limit exits with status 3; the collector's own
    # returns null).
    # :nodoc:
    def self.out_of_memory(size : LibC::SizeT) : Void*
      {% unless flag?(:gc_none) %}
        if collector_off?
          turn_collector_back_on
          return LibGC.malloc(size)
        end
      {% end %}
      if previous_handler = @@previous_out_of_memory_handler
        previous_handler.call(size)
      else
        Pointer(Void).null
      end
    end

    # Turns a collector that `turn_off_collector_until` turned off back on
    # before its heap reached the ceiling; does nothing otherwise. Called
    # without the collector's lock.
    # :nodoc:
    def self.turn_collector_back_on : Nil
      {% unless flag?(:gc_none) %}
        return unless collector_off?

        @@collector_off_ceiling_bytes = 0_u64
        GC.enable
      {% end %}
    end

    # The divisor for IR generation that a memory budget asks for (see
    # `MemoryBudget`), if any.
    class_property ir_generation_divisor : UInt64?

    # The heap size the collector passes to the heap resize callback, which
    # `heap_resized` compares with the ceiling: every byte the heap holds,
    # unmapped bytes included (`GC.stats.heap_size` leaves those out).
    # :nodoc:
    def self.full_heap_bytes : UInt64
      {% if flag?(:gc_none) %}
        0_u64
      {% else %}
        stats = GC.stats
        stats.heap_size + stats.unmapped_bytes
      {% end %}
    end

    # The heap size from which the collector runs with `@@tight_divisor`
    # (0: never; see `#tighten_above`). A memory budget sets it; specs set it
    # directly.
    # :nodoc:
    class_property tight_heap_bytes : UInt64 = 0_u64
    @@tight_divisor : UInt64 = FREE_SPACE_DIVISOR

    # Makes the collector collect with *divisor* (more often) once its heap
    # has grown to *heap_bytes*, and during IR generation. While the heap is
    # smaller it keeps collecting as before, so a build that stays far below
    # a memory budget pays nothing for it.
    def self.tighten_above(heap_bytes : Int64, divisor : UInt64) : Nil
      @@tight_heap_bytes = heap_bytes.to_u64
      @@tight_divisor = divisor
      self.ir_generation_divisor = divisor
      {% unless flag?(:gc_none) %}
        LibGC.set_on_heap_resize ->(heap_size : LibGC::Word) { GCTuning.heap_resized(heap_size.to_u64) }
        heap_resized(GC.stats.heap_size)
      {% end %}
    end

    # Called by the collector (with its lock held) when its heap grew, with
    # the full heap size (`full_heap_bytes`): turns a collector that
    # `turn_off_collector_until` turned off back on once the heap reaches
    # the ceiling, and applies `tighten_above`. `tighten_above` also calls it
    # directly, without the lock.
    # :nodoc:
    def self.heap_resized(heap_size : UInt64) : Nil
      {% unless flag?(:gc_none) %}
        if collector_off? && heap_size >= @@collector_off_ceiling_bytes
          @@collector_off_ceiling_bytes = 0_u64
          # `GC_enable` would take the lock the collector holds here.
          LibGC.dont_gc -= 1
        end

        return if @@tight_heap_bytes == 0 || heap_size < @@tight_heap_bytes
        return if LibGC.get_free_space_divisor >= @@tight_divisor
        LibGC.set_free_space_divisor(LibGC::Word.new(@@tight_divisor))
      {% end %}
    end

    # Runs the block, IR generation, with the divisor
    # `CRYSTAL_GC_IR_FREE_SPACE_DIVISOR` names, or else the one a memory
    # budget asks for, if any.
    def self.with_ir_generation_divisor(&)
      {% if flag?(:gc_none) || flag?(:wasm32) %}
        yield
      {% else %}
        divisor = ENV["CRYSTAL_GC_IR_FREE_SPACE_DIVISOR"]?.try(&.to_u64?) || ir_generation_divisor
        if divisor && divisor > 0
          previous_divisor = LibGC.get_free_space_divisor
          LibGC.set_free_space_divisor(LibGC::Word.new(divisor))
          begin
            yield
          ensure
            LibGC.set_free_space_divisor(previous_divisor)
          end
        else
          yield
        end
      {% end %}
    end

    # How much a code generation child of the build server allocates, at
    # least, between two collections (see `enter_build_server_child`).
    BUILD_SERVER_CHILD_MIN_BYTES_ALLOCATED = 500_000_000_u64

    # Sets how often the collector of a code generation child of the build
    # server (`InferReuse`) collects. The child starts with the typed program
    # of the server (4.4 GB of live data in an Amber app of 300 resources).
    #
    # A free space divisor of 1 (#64) let the child collect less while it
    # generated the code of an edit, but in the first build, whose child
    # generates the code of the whole program, it let the heap grow from 4.5
    # to 7.8 GB (2.7 GB more than the compiler's divisor); 2 and 3 did the
    # same (two collections in either case). Measured on amber300
    # (notes/rebuild-round3.md), the child now keeps the compiler's divisor
    # and collects after `BUILD_SERVER_CHILD_MIN_BYTES_ALLOCATED` at least:
    #
    # | Child setting | First build peak | Body edit peak | Collections in an edit |
    # |---|---|---|---|
    # | divisor 1 | 9.7 GB | 9.4 GB | 1 |
    # | compiler's divisor (10) | 9.2 GB | 8.6 GB | 2 |
    # | floor of 1 GB | 8.9 GB | 8.7 GB | 2 |
    # | floor of 500 MB | 8.7 GB | 8.7 GB | 2 |
    #
    # (The first-build peaks of the floors also leave out the owner shape walk,
    # see `Holder#walk_owner_shapes`.) An edit saves one collection at most with
    # a lower divisor, a fraction of a second, so the floor is set for memory.
    #
    # For measuring: `CRYSTAL_GC_CHILD_MIN_BYTES_ALLOCATED=N` sets the floor
    # (0 keeps the collector's), and `CRYSTAL_GC_CHILD_FREE_SPACE_DIVISOR=N` sets
    # a divisor as well (0 or unset keeps the compiler's).
    def self.enter_build_server_child : Nil
      {% unless flag?(:gc_none) || flag?(:wasm32) %}
        min_bytes_allocated = ENV["CRYSTAL_GC_CHILD_MIN_BYTES_ALLOCATED"]?.try(&.to_u64?) || BUILD_SERVER_CHILD_MIN_BYTES_ALLOCATED
        LibGC.set_min_bytes_allocd(LibC::SizeT.new(min_bytes_allocated)) if min_bytes_allocated > 0

        divisor = ENV["CRYSTAL_GC_CHILD_FREE_SPACE_DIVISOR"]?.try(&.to_u64?) || 0_u64
        return if divisor == 0

        LibGC.set_free_space_divisor(LibGC::Word.new(divisor))
        @@tight_divisor = divisor if @@tight_heap_bytes > 0 && @@tight_divisor > divisor
      {% end %}
    end

    # How much type inference allocates, at least, between two collections
    # (see `with_front_end_floor`).
    FRONT_END_MIN_BYTES_ALLOCATED = 256_000_000_u64

    # The variable that sets the floor `with_front_end_floor` applies.
    FRONT_END_MIN_BYTES_ALLOCATED_ENV = "CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED"

    # The floor `with_front_end_floor` applies: *env_value* (the value of
    # `FRONT_END_MIN_BYTES_ALLOCATED_ENV`) when it is set, 0 meaning none;
    # `FRONT_END_MIN_BYTES_ALLOCATED` when it is unset or empty. A memory
    # budget (*has_memory_budget*) keeps the collector's own policy.
    #
    # Raises `Crystal::Error` naming the variable and the value when the value
    # is not a whole number of bytes from 0 to `LibC::SizeT::MAX`, as
    # `MemoryBudget.parse` refuses a bad budget.
    def self.front_end_min_bytes_allocated(env_value : String?, has_memory_budget : Bool) : UInt64
      floor = FRONT_END_MIN_BYTES_ALLOCATED
      if env_value && !env_value.empty?
        parsed_floor = env_value.to_u64?
        unless parsed_floor && parsed_floor <= LibC::SizeT::MAX
          raise Error.new("Invalid #{FRONT_END_MIN_BYTES_ALLOCATED_ENV}: #{env_value.inspect} (a whole number of bytes from 0 to #{LibC::SizeT::MAX})")
        end
        floor = parsed_floor
      end
      has_memory_budget ? 0_u64 : floor
    end

    # Runs the block, type inference, with a floor on how much it allocates
    # between two collections, then gives the previous floor back, and
    # returns the block's value.
    #
    # The compiler's divisor (`FREE_SPACE_DIVISOR`) is set for programs whose
    # type inference keeps gigabytes. A small program collects every few tens
    # of megabytes instead: the reference app (compiler_benchmark) keeps about
    # 450 MB, allocates 1.8 GB during type inference and collected 59 times,
    # and the collector took 42% of the front end's wall time (no collection
    # at all: 1.97 s down to 1.14 s on m4-mini-02). With the floor it collects
    # 9 times, for about 270 MB more peak memory during type inference (498 to
    # 765 MB; 512 MB: 6 times, 680 MB more). A program whose live data is
    # above `FRONT_END_MIN_BYTES_ALLOCATED * FREE_SPACE_DIVISOR / 2` (about
    # 1.3 GB) already collects less often than the floor and is unchanged.
    #
    # Giving the previous floor back does not reset the allowance the
    # collector worked out after its last collection (see
    # `collect_if_collected_since`): the code that runs next, IR generation,
    # may allocate up to the floor (256 MB) before its first collection.
    #
    # `CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED=0` gives the old behavior back.
    def self.with_front_end_floor(& : -> T) : T forall T
      {% if flag?(:gc_none) || flag?(:wasm32) %}
        yield
      {% else %}
        floor = front_end_min_bytes_allocated(ENV[FRONT_END_MIN_BYTES_ALLOCATED_ENV]?, tight_heap_bytes > 0)
        return yield if floor == 0

        previous_floor = LibGC.get_min_bytes_allocd
        LibGC.set_min_bytes_allocd(LibC::SizeT.new(floor))
        begin
          yield
        ensure
          LibGC.set_min_bytes_allocd(previous_floor)
        end
      {% end %}
    end

    # The divisor of a build server's build child while it re-types an edit
    # (see `with_build_server_retype_divisor`).
    BUILD_SERVER_RETYPE_FREE_SPACE_DIVISOR = 2_u64

    # How much a re-typing may grow the heap before the build child gives
    # the free space back to the system (see `InferReuse::Server`).
    RETYPE_HEAP_GROWTH_TO_RETURN = 2_000_000_000_u64

    # Runs the block, the re-typing of an edit in a build child of the build
    # server, with a smaller divisor. The child starts with the server's
    # heap (5 GB in an Amber app of 300 resources). Typing the top-level code
    # of that app's routes file alone allocates about 19 GB; with the
    # compiler's divisor that was 26 full collections, 50 of the 54 s the
    # re-typing took. With 1 it took 13 to 16 s, and the heap grew to 12.8 GB;
    # 2 lets it grow by half before each collection. A body edit allocates
    # little and collects as before. `CRYSTAL_GC_RETYPE_FREE_SPACE_DIVISOR=N`
    # sets another one (0 keeps the compiler's), for measuring.
    def self.with_build_server_retype_divisor(&)
      {% if flag?(:gc_none) || flag?(:wasm32) %}
        yield
      {% else %}
        divisor = ENV["CRYSTAL_GC_RETYPE_FREE_SPACE_DIVISOR"]?.try(&.to_u64?) || BUILD_SERVER_RETYPE_FREE_SPACE_DIVISOR
        return yield if divisor == 0

        previous_divisor = LibGC.get_free_space_divisor
        LibGC.set_free_space_divisor(LibGC::Word.new(divisor))
        begin
          yield
        ensure
          LibGC.set_free_space_divisor(previous_divisor)
        end
      {% end %}
    end

    # The number of collections so far (0 without the collector).
    def self.collection_number : UInt64
      {% if flag?(:gc_none) %}
        0_u64
      {% else %}
        LibGC.gc_no.to_u64!
      {% end %}
    end

    # Collects once more if the collector collected since *collection_number*.
    #
    # The collector works out how much to allocate before its next collection
    # at the first allocation after a collection, from the divisor it has then,
    # and keeps that amount until it collects again. A re-typing that collected
    # with `BUILD_SERVER_RETYPE_FREE_SPACE_DIVISOR` left that amount (half the
    # heap or more) to the code generation child forked after it, whose divisor
    # and floor (`enter_build_server_child`) then did not apply: a body edit of
    # Grant300 grew the child's heap from 4.6 to 6.1 GB without a collection,
    # a peak 1.9 GB above the same edit's. One collection here, after the
    # divisor is back, makes the collector work it out again.
    def self.collect_if_collected_since(collection_number : UInt64) : Nil
      GC.collect if self.collection_number != collection_number
    end

    class_property? collects_at_stages : Bool = false
    class_property? traces_stages : Bool = false

    def self.configure_from_env : Nil
      started_at
      {% unless flag?(:gc_none) %}
        LibGC.set_free_space_divisor(LibGC::Word.new(free_space_divisor(ENV["CRYSTAL_GC_FREE_SPACE_DIVISOR"]?)))
      {% end %}
      {% unless flag?(:gc_none) || flag?(:wasm32) %}
        self.collects_at_stages = ENV["CRYSTAL_GC_COLLECT_AT_STAGES"]? == "1"
        self.traces_stages = ENV["CRYSTAL_GC_TRACE"]? == "1"
      {% end %}
    end

    class_getter started_at : Time::Instant = Time.instant

    # The process footprint now and its largest value so far, in bytes, as
    # the system counts them (macOS: `phys_footprint`; Linux: `VmRSS` and
    # `VmHWM`). Zero where neither is known.
    def self.footprint_bytes : {Int64, Int64}
      {% if flag?(:darwin) %}
        usage = uninitialized StaticArray(UInt64, 64)
        if LibDarwinProcessUsage.proc_pid_rusage(Process.pid.to_i32, LibDarwinProcessUsage::RUSAGE_INFO_V4, usage.to_unsafe.as(Void*)) == 0
          # rusage_info_v4: after the 16-byte UUID, ri_phys_footprint is the
          # 8th 64-bit field and ri_lifetime_max_phys_footprint the 29th.
          return {usage[9].to_i64, usage[30].to_i64}
        end
      {% elsif flag?(:linux) %}
        status = File.read("/proc/self/status") rescue nil
        if status
          resident = status.match(/^VmRSS:\s+(\d+)/m).try(&.[1].to_i64) || 0_i64
          resident_peak = status.match(/^VmHWM:\s+(\d+)/m).try(&.[1].to_i64) || 0_i64
          return {resident * 1024, resident_peak * 1024}
        end
      {% end %}
      {0_i64, 0_i64}
    end

    # With `CRYSTAL_GC_TRACE=1`, prints one line per finished stage: seconds
    # since the compiler started, the collector's numbers, the C allocator's
    # bytes in use (LLVM allocates there), the process footprint now and its
    # peak so far, and the processor time used so far.
    def self.stage_finished(name : String?) : Nil
      {% unless flag?(:gc_none) || flag?(:wasm32) %}
        GC.collect if collects_at_stages?
        return unless traces_stages?
        stats = GC.prof_stats
        footprint, footprint_peak = footprint_bytes
        times = Process.times
        # The C allocator's bytes come from the code generator's peak probe; the
        # LLVM-free frontend (`-Dwithout_llvm`) has no code generator to require.
        malloc_bytes = {% if flag?(:without_llvm) %} 0_i64 {% else %} PeakProbe.malloc_bytes_in_use {% end %}
        STDERR.printf("gc-trace stage=%s t=%.1f heap_mb=%.1f free_mb=%.1f unmapped_mb=%.1f since_gc_mb=%.1f collections=%d allocated_mb=%.1f divisor=%d malloc_mb=%.1f footprint_mb=%.1f footprint_peak_mb=%.1f user_s=%.1f system_s=%.1f\n",
          (name || "?").gsub(' ', '_'), started_at.elapsed.total_seconds, stats.heap_size / 1e6, stats.free_bytes / 1e6,
          stats.unmapped_bytes / 1e6, stats.bytes_since_gc / 1e6, stats.gc_no, (stats.bytes_before_gc + stats.bytes_since_gc) / 1e6,
          LibGC.get_free_space_divisor, malloc_bytes / 1e6, footprint / 1e6, footprint_peak / 1e6,
          times.utime, times.stime)
      {% end %}
    end
  end
end
