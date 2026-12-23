require "json"

lib LibBox
  struct Point
    @[Mark(1)]
    x : Int32
  end
end

puts LibBox::Point.new.x

annotation Mark
end
