macro tag(name)
  @[{{name}}]
  y = 1
end

def go
  [1].each { tag(Deprecated) }
  2
end

p go
