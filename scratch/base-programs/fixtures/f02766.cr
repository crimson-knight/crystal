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

alias MyCustom = Custom(Int32)

custom = MyCustom {1, 2, 3}
custom.value
