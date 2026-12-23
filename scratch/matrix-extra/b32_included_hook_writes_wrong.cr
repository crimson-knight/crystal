module Mixin
  macro included
    @[Bounds(x: 5..1)]
    def read(x : Int32)
      x
    end
  end
end
class Row
  include Mixin
end
puts Row.new.read(1)
