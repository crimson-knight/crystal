require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(key: "renamed")]
  struct Point
    x : Int32
  end
end

puts LibBox::Point.new.x
