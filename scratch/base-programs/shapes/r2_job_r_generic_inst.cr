macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Box(T)
  def self.mark(n)
    n + 100
  end
end
def go
  Box(Int32).mark(1)
end
p go
