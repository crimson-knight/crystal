require "primitives"

{% begin %}
  struct Vec2
    def initialize(@x : Float32, @y : Float32)
    end

    def y : Float32
      @y
    end
  end
{% end %}

class Holder
  @@unit = Vec2.new(1.0_f32, 2.0_f32)

  def self.unit : Vec2
    @@unit
  end
end

Holder.unit.y
