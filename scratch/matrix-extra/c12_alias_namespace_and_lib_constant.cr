lib LibThing
  MAX = 7
end
module Sizes
  SMALL = LibThing::MAX - 5
end
alias S = Sizes
@[Bounds(x: S::SMALL..LibThing::MAX)]
def read(x : Int32)
  x
end
puts read(2)
