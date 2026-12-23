macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

enum Color
  Red
  def mark(n)
    n + 100
  end
end
def go
  Color::Red.mark(1)
end
p go
