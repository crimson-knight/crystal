class Node
  def add
    if next_node = @next
      next_node.add
    else
      @next = Node.new
    end
  end
end

n = Node.new
n.add
n
