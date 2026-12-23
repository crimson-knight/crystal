struct Nil
  def to_i!
    0
  end
end

index = nil
if index
  a = index
  1
else
  if 1 == 1
    index = 1
  else
    1
  end
  a = index
  1
end
a.to_i!
