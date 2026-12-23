module App
  annotation Limit
  end
  private alias Bounds = Limit
  @[Bounds(5)]
  class Row
    @[Bounds(6)]
    getter size : Int32 = 2
  end
  puts {{ Row.annotation(Limit)[0] }}
end
puts App::Row.new.size
