class Row(T)
  @[Later]
  @x : T?
end
annotation Later
end
p Row(Int32).new.is_a?(Reference)
