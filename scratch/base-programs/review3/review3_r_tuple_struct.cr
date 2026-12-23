macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

module Goes
  def go
    mark(1)
  end
end
struct Tuple
  include Goes
  def mark(n)
    n + 100
  end
end
p({1, 2}.go)
