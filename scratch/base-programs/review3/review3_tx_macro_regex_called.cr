macro has(s, c)
  {{s}} =~ /@[{{c.id}}]/
end
def go(s)
  has(s, "b")
end
p go("a@b")
