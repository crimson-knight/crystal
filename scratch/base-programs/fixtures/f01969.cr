lib LibFoo
  fun foo(x : Void*) : Float64
end

LibFoo.foo(Pointer(Int32).malloc(1_u64))
