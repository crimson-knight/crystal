class Row
  LIST = [] of String
  macro method_added(method)
    LIST << {{ method.name.stringify }}
  end
  @[Bounds(x: 1..2)]
  def read(x : Int32) : Int32
    x
  end
end
puts Row.new.read(1)
puts Row::LIST
