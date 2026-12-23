@[Bounds(x: {1..5, "bad é %{value} " \
  "and more"})]
def read(x : Int32)
  x
end
@[Bounds(x: {1..5, <<-TEXT})]
  too %{value}
  many
  TEXT
def other(x : Int32)
  x
end
puts read(1)
