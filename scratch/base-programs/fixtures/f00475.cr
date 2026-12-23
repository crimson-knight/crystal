class Box(T)
  def initialize(value : T)
    @value = value
  end
end

b = Box.new(10)
