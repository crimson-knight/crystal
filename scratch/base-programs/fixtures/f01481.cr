lib Lib
  fun foo(x : Int32*)
end

x = Pointer(Int32).malloc(1_u64)
Lib.foo out x
