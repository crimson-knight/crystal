lib LibFoo
  struct Foo
    x : Int32
  end

  type FooT = Foo
end

foo = uninitialized LibFoo::FooT
foo.x
