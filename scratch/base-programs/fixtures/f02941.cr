require "prelude"

lib Lib
  struct Foo
    x : UInt8
    y : UInt16
  end

  union Bar
    foo : Foo
    padding : UInt8[6] # larger than `Foo`
  end
end

def foo
  a = uninitialized Lib::Bar
  a.padding.fill { |i| 1_u8 + i }
  a
end

foo.padding.sum
