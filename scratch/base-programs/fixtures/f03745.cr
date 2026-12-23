struct Int32
  def &+(other : Float)
    self + other
  end
end

def add(x, y = 1)
  x &+ y
end

value = 0
value &+= add(1, y: 2)
value &+= add(1, y: 1.3)
value.to_i!
