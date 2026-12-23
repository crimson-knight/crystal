struct Enum
  def ==(other : self)
    value == other.value
  end

  def ===(other)
    true
  end
end
