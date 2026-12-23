require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(key: "renamed")]
  union Cell
    x : Int32
  end
end

puts LibBox::Cell.new.x
