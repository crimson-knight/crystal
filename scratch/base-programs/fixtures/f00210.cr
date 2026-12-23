enum Color
  Red
end

enum AnotherColor
  Blue
end

def fill(x : Color | AnotherColor = :blue)
  x
end

fill()
