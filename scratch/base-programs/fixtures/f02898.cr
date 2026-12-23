lib LibFoo
  struct Struct
    x : Float32
    y : Int16
  end

  fun foo(s : Struct)
end

s = LibFoo::Struct.new
LibFoo.foo(s)
