require "prelude"

MIN_RANGE = -2374623294237463578
MAX_RANGE = -MIN_RANGE

class Hello(T)
  def self.t
    T
  end
end

Hello(MAX_RANGE).t
