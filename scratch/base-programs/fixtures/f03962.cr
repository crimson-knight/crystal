fun a(a : Void* -> Void*)
  pointerof(a).value.call(Pointer(Void).new(0_u64))
end
