class Baz
  def self.baz(x)
  end
end

class Foo
  def initialize
    Baz.baz(self)
    @foo = 1
  end

  def foo
    @foo
  end
end

Foo.new.foo + 1
