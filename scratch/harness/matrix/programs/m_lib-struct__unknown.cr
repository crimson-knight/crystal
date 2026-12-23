require "json"
annotation Mark
end

lib LibBox
  @[NoSuchName]
  struct Point
    x : Int32
  end
end

puts LibBox::Point.new.x
