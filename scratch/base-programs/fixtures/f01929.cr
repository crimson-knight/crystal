def baz(x)
end

class Foo
  def initialize
    baz(self)
    @foo = 1
  end

  def foo
    @foo
  end
end

Foo.new.foo + 1
