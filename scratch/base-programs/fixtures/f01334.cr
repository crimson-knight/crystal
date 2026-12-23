abstract class Foo
  def self.new : Bar
    Bar.new(1)
  end
end

class Bar < Foo
  def initialize(x)
  end
end

class Baz
  def initialize
    @foo = Foo.new
  end

  def foo
    @foo
  end
end

Baz.new.foo
