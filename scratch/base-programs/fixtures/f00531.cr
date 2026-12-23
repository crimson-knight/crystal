class Foo
  class Bar < self
  end
end

{{Foo::Bar.superclass}}
