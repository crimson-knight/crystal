# crystal: strict
# Returns a closure whose state outlives this invocation.
def make_counter(start : UInt8) : Proc(UInt8)
  value = start
  -> { value += 1_u8 }
end

first = make_counter(253_u8)
second = make_counter(0_u8)
puts first.call
puts second.call
puts first.call
