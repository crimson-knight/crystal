class Box(T)
  def initialize(x, value : T)
    @value = value
  end
end

b1 = Box.new(1, 10)
b2 = Box.new(1, false)
