lib LibFoo
  struct Baz
    lele : Int64
    lala : Int32
  end

  union Bar
    x : Int32
    y : Int64
    z : Baz
  end
end

a = Pointer(LibFoo::Bar).malloc(1_u64)
a.value.z = LibFoo::Baz.new
a.value.z.lala = 10
a.value.z.lala
