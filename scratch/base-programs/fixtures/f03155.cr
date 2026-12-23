module Closure
  @@atomic = uninitialized Int32

  def self.atomic
    pointerof(@@atomic).as(Void*)
  end
end

fun __crystal_malloc_atomic64(size : UInt64) : Void*
  Closure.atomic
end

struct Proc
  def closure_data
    func = self
    ptr = pointerof(func).as({Void*, Void*}*)
    ptr.value[1]
  end
end

x = 0
fn = -> do
  y = 0
  -> { x &+ y }
end

fn.call.closure_data.address == Closure.atomic.address
