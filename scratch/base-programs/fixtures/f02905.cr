lib LibFoo
  struct Struct
    x : Int64
    y : Int64
    z : Int8
  end

  fun foo(w : Int32) : Struct
end

str = LibFoo.foo(1)
