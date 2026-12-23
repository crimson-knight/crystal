macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

alias Pair = Tuple(Int32, Int32)
struct Tuple
  def self.mark(n)
    n + 100
  end
end
def go
  Pair.mark(1)
end
p go
