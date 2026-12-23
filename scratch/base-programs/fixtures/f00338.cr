lib LibC
  enum Foo
    A
  end
  struct Bar
    x : Foo
  end
end

f = LibC::Bar.new
f.x = LibC::Foo::A
f.x
