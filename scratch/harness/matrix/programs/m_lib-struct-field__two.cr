require "json"
annotation Mark
end

lib LibBox
  struct Point
    @[Mark(1)]
    @[JSON::Field(key: "renamed")]
    x : Int32
  end
end

puts LibBox::Point.new.x
