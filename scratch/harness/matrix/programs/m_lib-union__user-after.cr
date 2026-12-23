require "json"

lib LibBox
  @[Mark(1)]
  union Cell
    x : Int32
  end
end

puts LibBox::Cell.new.x

annotation Mark
end
