require "json"
annotation Mark
end

lib LibBox
  struct Point
    x : Int32
  end
end

puts LibBox::Point.new.x
