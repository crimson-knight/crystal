lib LibFoo
  struct Foo
    x : Int32*
  end
end

foo = LibFoo::Foo.new
foo.x = Pointer(Int32).new(1234_u64)
foo.x = nil
foo.x.address
