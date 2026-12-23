struct Nil
  def to_i!
    0
  end
end

if 1 == 2
  b = 2
end
b.to_i!
