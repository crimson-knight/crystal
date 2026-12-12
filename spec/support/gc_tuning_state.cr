# Runs the block with no memory budget applied to the compiler's collector,
# then gives back the state it found: the heap size from which a budget
# tightens collection, the divisor it asks of IR generation and the
# collector's free space divisor and allocation floor.
#
# A memory budget (`MemoryBudget#apply`, which `Crystal::Command.run` calls
# when a budget is given or a Linux control group sets a limit) changes this
# process-wide state, so a spec that applies one would otherwise change how
# the specs that run after it in the same process collect.
def with_gc_tuning_state_restored(&) : Nil
  previous_tight_heap_bytes = Crystal::GCTuning.tight_heap_bytes
  previous_keeps_floor = Crystal::GCTuning.keeps_front_end_floor_below_tight_heap?
  previous_ir_generation_divisor = Crystal::GCTuning.ir_generation_divisor
  {% unless flag?(:gc_none) || flag?(:wasm32) %}
    previous_resize_hook = LibGC.get_on_heap_resize
    previous_free_space_divisor = LibGC.get_free_space_divisor
    previous_min_bytes_allocated = LibGC.get_min_bytes_allocd
  {% end %}
  Crystal::GCTuning.tight_heap_bytes = 0_u64
  Crystal::GCTuning.keeps_front_end_floor_below_tight_heap = false
  Crystal::GCTuning.ir_generation_divisor = nil
  begin
    yield
  ensure
    Crystal::GCTuning.tight_heap_bytes = previous_tight_heap_bytes
    Crystal::GCTuning.keeps_front_end_floor_below_tight_heap = previous_keeps_floor
    Crystal::GCTuning.ir_generation_divisor = previous_ir_generation_divisor
    {% unless flag?(:gc_none) || flag?(:wasm32) %}
      LibGC.set_on_heap_resize(previous_resize_hook)
      LibGC.set_free_space_divisor(previous_free_space_divisor)
      LibGC.set_min_bytes_allocd(previous_min_bytes_allocated)
    {% end %}
  end
end
