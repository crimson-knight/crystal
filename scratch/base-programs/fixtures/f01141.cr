class Parent
  def initialize(foo)
  end
end

class Foo < Parent
  def initialize
    super(self)
    @foo = 1
  end

  def foo
    @foo
  end
end

Foo.new.foo
