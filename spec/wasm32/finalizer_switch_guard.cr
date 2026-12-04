# A finalizer runs inside Boehm GC's functions, which the compiler leaves out
# of the asyncify instrumentation on wasm32, so a finalizer must not switch
# fibers. This program checks both halves:
#
# 1. finalizers that finish without waiting still run (it prints how many);
# 2. a finalizer that switches fibers (it waits on a Channel while another
#    fiber is runnable) stops the program with exit status 1 and a FATAL line
#    on stderr, instead of corrupting memory.
#
# Build: bin/crystal build spec/wasm32/finalizer_switch_guard.cr -o wasm32_finalizer_switch_guard.wasm --target wasm32-wasi -Dwithout_iconv -Dwithout_openssl -Dwithout_zlib -Dwithout_mt
# Run:   wasmtime run -W exceptions=y wasm32_finalizer_switch_guard.wasm
# Expect: exit status 1; stdout "finalizers that finish: <more than 0>";
#         stderr starts with "FATAL: a finalizer tried to switch fibers".

class FinishingFinalizer
  @@finished_count = 0

  def self.finished_count : Int32
    @@finished_count
  end

  def finalize
    @@finished_count += 1
  end
end

class WaitingFinalizer
  def initialize(@channel : Channel(Nil))
  end

  def finalize
    @channel.receive
  end
end

# Allocates objects that nothing keeps, from a frame that has returned by the
# time the collector runs, so no stale stack slot keeps them alive.
@[NoInline]
def allocate_finishing_finalizers(count : Int32) : Nil
  count.times { FinishingFinalizer.new }
end

@[NoInline]
def allocate_waiting_finalizers(count : Int32, channel : Channel(Nil)) : Nil
  count.times { WaitingFinalizer.new(channel) }
end

@[NoInline]
def collect_and_churn : Nil
  GC.collect
  10_000.times { Bytes.new(64) }
  GC.collect
end

allocate_finishing_finalizers(1_000)
collect_and_churn
puts "finalizers that finish: #{FinishingFinalizer.finished_count}"
STDOUT.flush
exit 2 if FinishingFinalizer.finished_count == 0

# A second runnable fiber, so the waiting finalizer's Channel#receive switches
# to it; with the main fiber alone the receive would wait forever instead.
spawn { loop { Fiber.yield } }
channel = Channel(Nil).new
allocate_waiting_finalizers(1_000, channel)
collect_and_churn
puts "no waiting finalizer ran"
exit 3
