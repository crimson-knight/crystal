module Dexable(T)
end

struct Uple(T)
  extend Dexable(Uple(String))
  include Dexable(T)
end

Uple(String).new.as(Dexable(String))
