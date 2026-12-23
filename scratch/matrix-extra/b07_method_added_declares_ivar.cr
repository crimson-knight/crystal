class Row
  macro method_added(method)
    {% if method.name.stringify == "read" %}
    @seen : Int32 = 3
    {% end %}
  end
  @[Bounds(x: 1..2)]
  def read(x : Int32) : Int32
    x
  end
end
puts Row.new.read(1)
