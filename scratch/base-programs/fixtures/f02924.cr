lib LibFoo
  struct Foo
    x : Int32
  end
end

f = LibFoo::Foo.new x: 123
f.@x
