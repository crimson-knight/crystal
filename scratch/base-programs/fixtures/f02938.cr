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

class String
  def to_unsafe
    pointerof(@c)
  end
end

str = "00XX0"
foo = str.to_unsafe.as(LibFoo::Bar*)
foo.value.b.short.to_i
