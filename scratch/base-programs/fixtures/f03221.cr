class Foo
  def initialize(x = 1)
    @x = x
  end

  def self.new(x : String)
    new(1)
  end

  def x
    @x
  end
end

Foo.new
Foo.new(1)
Foo.new("hello").x
