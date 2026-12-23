class Foo
end

class Bar < Foo
  def self.foo
    1
  end
end

foo = Bar || Foo
foo.responds_to?(:foo)
