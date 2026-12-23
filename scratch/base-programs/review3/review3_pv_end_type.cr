private module Inner
  annotation Tag
  end
end
class Row
  @[Inner::Tag]
end
p 1
