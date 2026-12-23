lib LibFoo
  union Foo
    x : Int8
  end
end

a = 12345

foo = LibFoo::Foo.new
foo.x = a
foo.x
