lib LibC
  struct Node
    next : Node*
  end
end

node = LibC::Node.new
node.next
