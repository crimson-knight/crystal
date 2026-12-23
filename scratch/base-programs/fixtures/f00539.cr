class Foo
  class Bar < self
  end

  class Baz < self
  end
end

{ {{ Foo::Bar.superclass }}, {{ Foo::Baz.superclass }} }
