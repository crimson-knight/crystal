module Dexable(T)
  def dex
    42
  end
end

struct Uple(T)
  extend Dexable(Uple(String))
  include Dexable(T)
end

Uple(String).new.as(Dexable(String)).dex
