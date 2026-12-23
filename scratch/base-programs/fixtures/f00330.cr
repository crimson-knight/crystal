struct Int32
  def self.foo
    0
  end
end

class Node
  @child : Node?

  def sum : Int32
    if child = @child
      child.call(&.sum)
    else
      0
    end
  end

  def call(&block : self -> T) forall T
    T.foo
  end
end

Node.new.sum
