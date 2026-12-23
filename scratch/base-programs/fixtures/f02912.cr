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
bar = LibC::Bar.new
bar.y = 2
foo.value.bar = bar

foo.value.bar.y
