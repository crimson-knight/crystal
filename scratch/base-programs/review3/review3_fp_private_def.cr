private def mark(name)
  name + 100
end
macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

private def go
  mark(1)
end
p go
