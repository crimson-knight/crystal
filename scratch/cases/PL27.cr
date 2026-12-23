@[Bounds(v: 1..2)]
def ok(v : Int32)
  raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
  v
end
def read : Int32
  {% if true %}
    @[Bounds(x: 1..2)]
    1
  {% end %}
end
p read
