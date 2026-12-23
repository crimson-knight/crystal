annotation Mark
end
class Row
  macro method_added(method)
    {% unless method.name.stringify == "seen" %}
    @seen : Int32 = 3
    {% end %}
  end
  @[Mark(1)]
  def read
    @seen
  end
end
puts Row.new.read
puts {{ Row.instance_vars.size.stringify }}
