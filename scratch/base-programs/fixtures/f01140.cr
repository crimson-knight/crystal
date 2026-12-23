class Foo
  def initialize
    a = self
    @foo = 1
  end

  def foo
    @foo
  end
end

class Other
  def initialize(foo)
  end
end

Foo.new.foo
