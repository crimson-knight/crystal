require "json"
annotation Mark
end

lib LibBox
  union Cell
    x : Int32
  end
end

puts LibBox::Cell.new.x
