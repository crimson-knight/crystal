# A smoke check that a fresh allocation held only across a callee that
# collects and allocates keeps its contents in a --release build, which goes
# through the asyncify level settings and the final -O3. It is a weak
# detector: in review 3's negative control it failed 1 time in 2,000 with no
# `--spill-pointers` at all, and not at all with an `-O3` pass put ahead of the
# spill. What keeps that order is the flag spec in
# spec/compiler/compiler_spec.cr, which pins the exact wasm-opt arguments.
#
# Build: bin/crystal build spec/wasm32/gc_root_across_collect.cr -o wasm32_gc_root_across_collect.wasm --target wasm32-wasi -Dwithout_iconv -Dwithout_openssl -Dwithout_zlib -Dwithout_mt --release
# Run:   wasmtime run -W exceptions=y wasm32_gc_root_across_collect.wasm
# Expect: exit status 0 and "roots kept: 2000 of 2000".

class Payload
  getter list_of_values : Array(Int32)

  def initialize(seed : Int32)
    @list_of_values = Array(Int32).new(16) { |index| seed &* 31 &+ index }
  end

  def intact?(seed : Int32) : Bool
    list_of_values.each_with_index.all? { |value, index| value == seed &* 31 &+ index }
  end
end

# Collects, then allocates and drops enough to reuse any memory the
# collector freed, so a freed Payload would be overwritten.
@[NoInline]
def collect_and_reuse(seed : Int32) : Int32
  GC.collect
  garbage = 0
  64.times { |index| garbage &+= Array(Int32).new(16, seed &+ index).sum }
  garbage
end

@[NoInline]
def payload_survives?(seed : Int32) : Bool
  # The fresh Payload is held only across the collecting call, then read.
  Payload.new(seed).tap { collect_and_reuse(seed) }.intact?(seed)
end

kept_count = (1..2000).count { |seed| payload_survives?(seed) }
puts "roots kept: #{kept_count} of 2000"
exit(kept_count == 2000 ? 0 : 1)
