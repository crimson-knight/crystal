lib LibThing
  struct Pair
    @[Bounds(x: 1..2)]
    a : Int32
  end
end
x = LibThing::Pair.new
x.a = 3
puts x.a
