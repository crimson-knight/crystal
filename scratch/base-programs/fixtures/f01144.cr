class Foo
  def initialize
    bar
    @foo = 1
  end

  def bar
    self.class.foo
  end

  def foo
    @foo
  end

  def self.foo
  end
end

Foo.new.foo
