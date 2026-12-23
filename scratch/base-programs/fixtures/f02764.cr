class Custom(T)
  def initialize
    @value = 0
  end

  def <<(element : T)
    @value &+= element
  end

  def value
    @value
  end
end

custom = Custom(Int32) {1, 2, 3}
custom.value
