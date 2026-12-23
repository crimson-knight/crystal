module Hooked
  macro included
    def initialize(x : Int32)
      @x = x &* 2
    end
  end
end

struct Refused
  include Hooked
  @x : Int32 = 0
end
