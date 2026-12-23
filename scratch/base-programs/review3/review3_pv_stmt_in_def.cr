private module Inner
  annotation Tag
  end
end
def go
  @[Inner::Tag]
  x = 1
  x
end
p go
