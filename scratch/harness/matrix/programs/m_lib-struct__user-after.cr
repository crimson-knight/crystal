require "json"

lib LibBox
  @[Mark(1)]
  struct Point
    x : Int32
  end
end

puts LibBox::Point.new.x

annotation Mark
end
