struct Nil
  def to_i!
    0
  end
end

b = 1
while b == 1
  a = 1
  b = 2
end
a.to_i!
