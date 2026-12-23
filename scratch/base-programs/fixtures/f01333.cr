class Foo(T)
  def self.new : Bar(T)
    Bar(T).new
  end
end

class Bar(T)
end

class Baz
  def initialize
    @x = Foo(Int32).new
  end

  def x
    @x
  end
end

Baz.new.x
