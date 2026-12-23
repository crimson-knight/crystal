require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  struct Point
    x : Int32
  end
end

puts LibBox::Point.new.x
