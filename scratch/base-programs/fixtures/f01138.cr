class Foo
  def initialize
    do_something
    @foo = 1
  end

  def foo
    @foo
  end

  def do_something
    Other.new(self)
  end
end

class Other
  def initialize(foo)
  end
end

Foo.new.foo
