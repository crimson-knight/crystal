# Study W2 (2026-12-19) prototype: measures the garbage collector inside the
# frontend, and switches the cheap collector levers on from the environment.
# Compiled in only with `-Dfrontend_gc_probe`; a build without the flag is
# unchanged.
#
# Environment (all optional; the probe does nothing unless W2_GC_PROBE=1):
#
# * `W2_GC_PROBE=1`: time every collection with the collector's own START and
#   END events on the WASI monotonic clock (the page's `performance.now()`
#   under a browser host), time every compiler stage, and print one line
#   `W2PROBE {json}` to standard error when the process ends.
# * `W2_FREE_SPACE_DIVISOR=N`: `GC_set_free_space_divisor(N)`.
# * `W2_MIN_BYTES_ALLOCATED=N`: `GC_set_min_bytes_allocd(N)`, the least the
#   program allocates between two collections.
# * `W2_COLLECT_AT_STAGES=1`: a full collection when each stage ends.
# * `W2_PHASE_REGION=1`: no collection inside a stage, one full collection
#   when each stage ends (each stage's garbage is freed together).
# * `W2_INCREMENTAL=1`: `GC_enable_incremental`; the report says whether the
#   collector accepted it.
# * `W2_FINAL_COLLECT=1`: one timed full collection after the check, to
#   measure a collection at the final live heap.
{% if flag?(:frontend_gc_probe) %}
  {% unless flag?(:gc_none) %}
    lib LibGC
      fun w2_set_free_space_divisor = GC_set_free_space_divisor(value : Word)
      fun w2_set_min_bytes_allocd = GC_set_min_bytes_allocd(value : SizeT)
      fun w2_enable_incremental = GC_enable_incremental
      fun w2_is_incremental_mode = GC_is_incremental_mode : Int
      fun w2_get_heap_size = GC_get_heap_size : SizeT
    end
  {% end %}

  module Crystal
    module FrontendGCProbe
      PAUSE_CAPACITY = 1 << 16

      record Stage, name : String, started_ms : Float64, ended_ms : Float64, heap_bytes : UInt64,
        free_bytes : UInt64, allocated_bytes : UInt64, collections : UInt64

      @@enabled = false
      @@collects_at_stages = false
      @@phase_region = false
      @@final_collect = false
      @@incremental_asked = false
      @@incremental_mode = -1
      @@pause_start = Pointer(Float64).null
      @@pause_length = Pointer(Float64).null
      @@pause_heap = Pointer(Float64).null
      @@pause_count = 0
      @@collection_started = 0_u64
      @@stage_started_ms = 0.0
      @@started_ms = 0.0
      @@list_of_stages = [] of Stage

      def self.now_ms : Float64
        Crystal::System::Time.ticks.to_f64 / 1_000_000.0
      end

      def self.collection_started=(value : UInt64) : UInt64
        @@collection_started = value
      end

      def self.record_pause(ended : UInt64, heap_bytes : UInt64) : Nil
        return if @@pause_count >= PAUSE_CAPACITY
        @@pause_start[@@pause_count] = @@collection_started.to_f64 / 1_000_000.0
        @@pause_length[@@pause_count] = (ended - @@collection_started).to_f64 / 1_000_000.0
        @@pause_heap[@@pause_count] = heap_bytes.to_f64
        @@pause_count += 1
      end

      def self.setup : Nil
        return unless ENV["W2_GC_PROBE"]? == "1"
        @@enabled = true
        @@started_ms = now_ms
        @@pause_start = LibC.malloc(PAUSE_CAPACITY * 8).as(Pointer(Float64))
        @@pause_length = LibC.malloc(PAUSE_CAPACITY * 8).as(Pointer(Float64))
        @@pause_heap = LibC.malloc(PAUSE_CAPACITY * 8).as(Pointer(Float64))
        {% unless flag?(:gc_none) %}
          LibGC.set_on_collection_event(->(event : LibGC::EventType) {
            if event.start?
              FrontendGCProbe.collection_started = Crystal::System::Time.ticks
            elsif event.end?
              FrontendGCProbe.record_pause(Crystal::System::Time.ticks, LibGC.w2_get_heap_size.to_u64)
            end
            nil
          })
          ENV["W2_FREE_SPACE_DIVISOR"]?.try(&.to_u64?).try { |divisor| LibGC.w2_set_free_space_divisor(LibGC::Word.new(divisor)) if divisor > 0 }
          ENV["W2_MIN_BYTES_ALLOCATED"]?.try(&.to_u64?).try { |bytes| LibGC.w2_set_min_bytes_allocd(LibC::SizeT.new(bytes)) if bytes > 0 }
          if ENV["W2_INCREMENTAL"]? == "1"
            @@incremental_asked = true
            LibGC.w2_enable_incremental
            @@incremental_mode = LibGC.w2_is_incremental_mode.to_i32
          end
          @@collects_at_stages = ENV["W2_COLLECT_AT_STAGES"]? == "1"
          @@phase_region = ENV["W2_PHASE_REGION"]? == "1"
          @@final_collect = ENV["W2_FINAL_COLLECT"]? == "1"
          GC.disable if @@phase_region
        {% end %}
        at_exit { report }
      end

      def self.stage_started(name : String) : Nil
        return unless @@enabled
        @@stage_started_ms = now_ms
      end

      def self.stage_finished(name : String) : Nil
        return unless @@enabled
        ended_ms = now_ms
        {% unless flag?(:gc_none) %}
          if @@phase_region
            GC.enable
            GC.collect
            GC.disable
          elsif @@collects_at_stages
            GC.collect
          end
          LibGC.get_heap_usage_safe(out heap_size, out free_bytes, out unmapped_bytes, out bytes_since_gc, out total_bytes)
          @@list_of_stages << Stage.new(name, @@stage_started_ms, ended_ms, heap_size.to_u64, free_bytes.to_u64, total_bytes.to_u64, LibGC.gc_no.to_u64)
        {% else %}
          @@list_of_stages << Stage.new(name, @@stage_started_ms, ended_ms, 0_u64, 0_u64, 0_u64, 0_u64)
        {% end %}
      end

      def self.report : Nil
        ended_ms = now_ms
        final_collect_ms = -1.0
        heap_size = 0_u64
        free_bytes = 0_u64
        total_bytes = 0_u64
        collections = 0_u64
        free_after_final = 0_u64
        pauses_in_check = @@pause_count
        {% unless flag?(:gc_none) %}
          LibGC.get_heap_usage_safe(out heap_size_now, out free_bytes_now, out unmapped_bytes_now, out bytes_since_gc_now, out total_bytes_now)
          heap_size = heap_size_now.to_u64
          free_bytes = free_bytes_now.to_u64
          total_bytes = total_bytes_now.to_u64
          collections = LibGC.gc_no.to_u64
          if @@final_collect
            GC.enable if @@phase_region
            collect_started = now_ms
            GC.collect
            final_collect_ms = now_ms - collect_started
            LibGC.get_heap_usage_safe(out heap_size_after, out free_bytes_after, out unmapped_bytes_after, out bytes_since_gc_after, out total_bytes_after)
            free_after_final = free_bytes_after.to_u64
            heap_size = heap_size_after.to_u64
          end
        {% end %}
        text = String.build do |io|
          io << "W2PROBE {\"started_ms\":" << @@started_ms << ",\"ended_ms\":" << ended_ms
          io << ",\"heap_bytes\":" << heap_size << ",\"free_bytes\":" << free_bytes << ",\"allocated_bytes\":" << total_bytes
          io << ",\"collections\":" << collections << ",\"final_collect_ms\":" << final_collect_ms
          io << ",\"free_bytes_after_final_collect\":" << free_after_final
          io << ",\"incremental_asked\":" << @@incremental_asked << ",\"incremental_mode\":" << @@incremental_mode
          io << ",\"gc_none\":" << {{ flag?(:gc_none) }}
          io << ",\"pause_start_ms\":["
          pauses_in_check.times { |index| io << "," if index > 0; io << @@pause_start[index] }
          io << "],\"pause_ms\":["
          pauses_in_check.times { |index| io << "," if index > 0; io << @@pause_length[index] }
          io << "],\"pause_heap_bytes\":["
          pauses_in_check.times { |index| io << "," if index > 0; io << @@pause_heap[index].to_u64 }
          io << "],\"stages\":["
          @@list_of_stages.each_with_index do |stage, index|
            io << "," if index > 0
            io << "{\"name\":" << stage.name.inspect << ",\"started_ms\":" << stage.started_ms << ",\"ended_ms\":" << stage.ended_ms
            io << ",\"heap_bytes\":" << stage.heap_bytes << ",\"free_bytes\":" << stage.free_bytes
            io << ",\"allocated_bytes\":" << stage.allocated_bytes << ",\"collections\":" << stage.collections << "}"
          end
          io << "]}\n"
        end
        LibC.write(2, text.to_unsafe, text.bytesize)
      end
    end

    class ProgressTracker
      def stage(name, *, started_at : Time? = nil, &)
        FrontendGCProbe.stage_started(name)
        begin
          previous_def(name, started_at: started_at) { yield }
        ensure
          FrontendGCProbe.stage_finished(name)
        end
      end
    end
  end
{% end %}
