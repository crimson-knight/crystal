require "prelude"

abstract struct Foo
  def initialize
    @x = 21
  end

  def x
    a = @x
    a
  end
end

struct Bar < Foo
  def initialize
    @x = 42
  end
end

struct Baz < Foo
end

(Bar || Baz).new.x
