lib LibFoo
  struct Struct
    x : Int64
    y : Int16
  end

  fun foo : Struct
end

str = LibFoo.foo
