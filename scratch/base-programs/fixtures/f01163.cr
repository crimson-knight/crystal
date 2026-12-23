class Bar; end
class Baz < Bar; end

class Foo(T)
  @x : T.class

  def initialize(@x : T.class)
  end

  def x
    @x
  end
end

Foo(Bar).new(Bar).x
