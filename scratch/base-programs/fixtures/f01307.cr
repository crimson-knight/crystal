class Node; end
class SubNode < Node; end

class Foo
  def initialize(@x : Node | Int32)
  end

  def x
    @x
  end
end

Foo.new(1).x
