class Foo
end

class Bar < Foo
  def self.foo
    1
  end
end

foo = Foo || Bar
foo.responds_to?(:foo)
