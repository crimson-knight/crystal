lib LibFoo
  struct Foo
    x : Int32
  end
end

foo = LibFoo::Foo.new
foo.x = 123_u8
foo.x
