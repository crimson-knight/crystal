private module Inner
  annotation Tag
  end
end
[1].each do
  @[Inner::Tag]
  x = 1
  p x
end
