macro has(c)
  `echo @[{{c.id}}]`
end
def go
  has("b")
end
p go
