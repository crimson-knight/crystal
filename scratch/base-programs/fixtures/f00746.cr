abstract class Node
end

def foo(nodes : Pointer(Node))
  foo nodes.value
end

a = Pointer(Node).new(0_u64)
foo a
