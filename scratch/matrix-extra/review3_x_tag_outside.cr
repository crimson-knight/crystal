macro tag(name)
  @[{{name}}]
  y = 1
end

def go
  tag(Deprecated)
  2
end

p go
