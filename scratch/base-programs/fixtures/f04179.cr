b = uninitialized Nil | Bool
pointerof(b).value = false
u = uninitialized Bool | {Void*, Void*} | Nil
pointerof(u).value = {Pointer(Void).new(0xffffffffffffffff_u64), Pointer(Void).new(0xffffffffffffffff_u64)}
pointerof(u).value = b

address = pointerof(u).address &+ sizeof(typeof(u)) &- sizeof(Void*)
Pointer(Void*).new(address).value.address
