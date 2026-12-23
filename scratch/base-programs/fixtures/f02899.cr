lib LibFoo
  struct Struct
    x : Int8
    y : Int16
  end

  fun foo(...)
end

s = LibFoo::Struct.new
LibFoo.foo(s)
