class Row
  @@seen = 0
  macro method_added(method)
    {% if method.name.stringify == "read" %}
    @@seen = 3
    {% end %}
  end
  @[Bounds(x: 1..2)]
  def read(x : Int32) : Int32
    x
  end
  def seen
    @@seen
  end
end
puts Row.new.read(1)
puts Row.new.seen
