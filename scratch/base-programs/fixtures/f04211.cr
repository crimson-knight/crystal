require "prelude"

class Ref
end

class Foo
  def foo
    bar self
  end
end

class Bar < Foo
end

class Baz < Foo
  def initialize
    @x = Ref.new
  end

  def x
    @x
  end
end

def bar(x)
end

def bar(x : Baz)
  x.x.to_s
end

f = Foo.new || Bar.new
f.foo
