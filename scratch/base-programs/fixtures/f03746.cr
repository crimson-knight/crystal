class Foo
  @value : Int32

  def initialize(x, y = 2, z = 3)
    @value = x &+ y &+ z
  end

  def value
    @value
  end
end

Foo.new(1, z: 10).value
