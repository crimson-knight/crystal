fun a(a : Void* -> Void*)
  Pointer(Proc((Void* -> Void*), Void*)).new(0_u64).value.call(a)
end
