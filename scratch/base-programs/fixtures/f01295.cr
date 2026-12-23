class Foo; end
class Bar < Foo; end

class Baz
  def initialize(@x : Foo)
  end

  def x
    @x
  end
end

Baz.new(Foo.new).x
