require "json"
annotation Mark
end

lib LibBox
  struct Point
    @[Deprecated("use other")]
    x : Int32
  end
end

puts LibBox::Point.new.x
