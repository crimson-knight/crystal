@[Bounds(v: 1..2)]
def ok(v : Int32)
  raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
  v
end
LIMIT = begin
  {% if true %}
    @[Bounds(x: 1..2)]
    y = 1
    y
  {% end %}
end
p LIMIT
