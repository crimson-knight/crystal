module Geo
  struct Bounds(T)
  end

  def self.make
    {% begin %}
      # corners, written as @[
      Bounds(Int32).new
    {% end %}
  end
end

p Geo.make
