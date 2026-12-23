require "json"
annotation Mark
end

lib LibBox
  struct Point
    @[JSON::Field(ignore: true)]
    x : Int32
  end
end

puts LibBox::Point.new.x
