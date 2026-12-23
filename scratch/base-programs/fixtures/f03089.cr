struct Vec2
  def initialize(@x : Float32, @y : Float32)
  end

  def x : Float32
    @x
  end

  def y : Float32
    @y
  end

  ZERO = Vec2.new(0.0_f32, 0.0_f32)
  UNIT = Vec2.new(1.0_f32, 2.0_f32)
end

struct State
  @position : Vec2 = Vec2::ZERO
  @flags : UInt32 = 3_u32
  @spin : Vec2 = Vec2::ZERO

  def initialize
  end

  def initialize(@position : Vec2, @flags : UInt32)
  end

  def position : Vec2
    @position
  end

  def flags : UInt32
    @flags
  end

  def spin : Vec2
    @spin
  end
end
