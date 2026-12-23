lib LibFoo
  struct Baz
    y : Int32
  end
  struct Bar
    x : Baz
  end
end
bar = Pointer(LibFoo::Bar).malloc(1_u64)
bar.value.x.y
