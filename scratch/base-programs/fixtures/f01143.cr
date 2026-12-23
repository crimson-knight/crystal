class Foo
  def initialize
    self.class.foo
    @foo = 1
  end

  def foo
    @foo
  end

  def self.foo
  end
end

Foo.new.foo
