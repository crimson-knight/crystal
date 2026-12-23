class Foo
  class Foo
  end

  def self.foo
    Foo::Foo
  end
end

Foo.foo
