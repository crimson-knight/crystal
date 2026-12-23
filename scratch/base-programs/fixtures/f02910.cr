lib LibFoo
  union Bar
    x : Int32
    y : Int64
  end

  struct Baz
    lala : Bar
  end
end

a = Pointer(LibFoo::Baz).malloc(1_u64)
a.value.lala.x = 10
a.value.lala.x
