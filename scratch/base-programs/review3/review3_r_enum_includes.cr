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
enum Color
  Red
  include Goes
  def mark(n)
    n + 100
  end
end
p Color::Red.go
