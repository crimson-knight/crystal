require "json"
annotation Mark
end

lib LibBox
  @[NoSuchName]
  union Cell
    x : Int32
  end
end

puts LibBox::Cell.new.x
