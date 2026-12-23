class Foo
  def initialize
    @foo = 1
  end

  def initialize(other)
  end

  def foo
    @foo
  end
end

Foo.new.foo + 1
