class Node
  def initialize
    @x = nil
  end

  def initialize(@x : self)
  end

  def x
    @x
  end
end

class SubNode < Node; end

Node.new.x
