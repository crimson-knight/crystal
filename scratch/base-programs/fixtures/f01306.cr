class Node; end
class SubNode < Node; end

class Foo
  def initialize(@x : Node -> Node)
  end

  def x
    @x
  end
end

Foo.new(->(x : Node) { x }).x
