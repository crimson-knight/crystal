struct Float
  def &+(other)
    self + other
  end
end

struct Int32
  def &+(other : Float)
    self + other
  end
end

class Foo
  @value : Int32 | Float32

  def initialize(value)
    @value = value
  end
  def value=(@value); end
  def value; @value; end
end

f = Foo.new(1)
f.value = 1.5_f32
(f.value &+ f.value).to_f
