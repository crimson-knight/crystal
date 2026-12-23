lib LibFoo
  union Foo
    bytes : UInt8[4]
    short : UInt16
  end

  struct Bar
    a : Int8
    b : Foo
  end
end

sizeof(LibFoo::Bar)
