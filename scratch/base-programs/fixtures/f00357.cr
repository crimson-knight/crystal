lib LibFoo
  struct Foo
    x : Int32
  end
end

foo = LibFoo::Foo.new
foo.x = 1_u8
foo.x
