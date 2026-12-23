class Foo
  @@foo = new

  def self.foo
    ->@@foo.foo
  end

  def foo
    1
  end
end

Foo.foo
