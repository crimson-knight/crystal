require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(ignore: true)]
  union Cell
    x : Int32
  end
end

puts LibBox::Cell.new.x
