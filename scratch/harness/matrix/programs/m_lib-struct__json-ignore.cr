require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(ignore: true)]
  struct Point
    x : Int32
  end
end

puts LibBox::Point.new.x
