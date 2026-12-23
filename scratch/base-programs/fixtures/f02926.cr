lib LibFoo
  struct Foo
    x : Int8
  end
end

a = 12345 || 12346_u16

foo = LibFoo::Foo.new
foo.x = a
foo.x
