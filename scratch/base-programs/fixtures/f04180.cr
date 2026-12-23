struct Payload
  @pointer = Pointer(Void*).new(0xffffffffffffffff_u64)
end
u = uninitialized Tuple(Payload, Payload) | Payload | Nil
pointerof(u).value = {Payload.new, Payload.new}
pointerof(u).value = Payload.new

address = pointerof(u).address &+ sizeof(typeof(u)) &- sizeof(Void*)
Pointer(Void*).new(address).value.address
