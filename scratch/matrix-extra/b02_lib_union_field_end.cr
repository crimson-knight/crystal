lib LibThing
  union Value
    a : Int32
    @[Bounds(x: 1..2)]
  end
end
x = LibThing::Value.new
puts x.a
