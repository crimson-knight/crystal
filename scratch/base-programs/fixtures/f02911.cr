lib LibC
  struct Bar
    y : Int32
  end

  struct Foo
    x : Int32
    bar : Bar
  end
end

foo = Pointer(LibC::Foo).malloc(1_u64)
(foo.as(Int32*) + 1_i64).value = 2

foo.value.bar.y
