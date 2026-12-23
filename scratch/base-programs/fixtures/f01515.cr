lib Foo
  fun foo(x : Int32*) : Int64
end

a = 1 == 1 ? nil : Pointer(Int32).malloc(1_u64)
Foo.foo(a)
