macro mark(name)
  @[{{name}}]
  y = 1
end
private def mark(name)
  name + 1
end
private def go
  mark(1)
end
p go
