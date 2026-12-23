macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Box(T)
  def mark(name)
    name + 100
  end
end
def configure(&)
  with Box(Int32).new yield
end
def go
  configure { mark(1) }
end
p go
