class String
  def size
    10
  end
end

class Foo
  def initialize(@foo : Int32)
  end

  def self.new(bar) : self
    new bar.size
  end

  def self.new : self
    new "foo"
  end

  def foo
    @foo
  end
end

Foo.new.foo
