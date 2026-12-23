require "prelude"

module Mod
end

def foo
  ptr = Pointer(Mod).malloc(1_u64)
  yield ptr.value
  123
rescue
  456
end

foo { |x| x.coco }
