lib LibFoo
  struct Struct
    x : Int64
    y : Int64
    z : Int8
  end

  fun foo(s : Struct)
end

s = LibFoo::Struct.new
LibFoo.foo(s)
