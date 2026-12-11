require "./wasm_boundary"

WasmBoundary.observe("gc.collects") do
  50_000.times { |index| Array(Int32).new(256, index) }
  GC.collect
  heap_size = GC.stats.heap_size
  if heap_size < 64_u64 * 1024 * 1024
    {"works", "50,000 short-lived 1 KiB arrays leave a #{heap_size // 1024} KiB heap after GC.collect"}
  else
    {"no", "heap is #{heap_size} bytes after GC.collect"}
  end
end

WasmBoundary.observe("gc.roots_survive") do
  list_of_kept = Array.new(1_000) { |index| "kept #{index}" }
  20_000.times { |index| "garbage #{index}" * 4 }
  GC.collect
  if list_of_kept.each_with_index.all? { |text, index| text == "kept #{index}" }
    {"works", "1,000 live strings intact across collections"}
  else
    {"no", "a live string changed during a collection"}
  end
end

class FinalizedProbe
  class_property count_of_finalized = 0

  def finalize
    FinalizedProbe.count_of_finalized += 1
  end
end

def make_finalized_probes : Nil
  200.times { FinalizedProbe.new }
end

WasmBoundary.observe("gc.finalize") do
  make_finalized_probes
  3.times { GC.collect }
  count = FinalizedProbe.count_of_finalized
  if count > 0
    {"works", "finalizers run after GC.collect (#{count} of 200 here; the collector is conservative)"}
  else
    {"no", "no finalizer ran"}
  end
end

WasmBoundary.observe("gc.weak_ref") do
  target = "weakly held " * 3
  reference = WeakRef.new(target)
  reference.value.same?(target) ? {"works", "WeakRef#value of a live object"} : {"no", "WeakRef#value is nil"}
end

WasmBoundary.observe("gc.stats") do
  stats = GC.stats
  stats.heap_size > 0 ? {"works", "GC.stats reports the heap size"} : {"no", "heap_size is 0"}
end
