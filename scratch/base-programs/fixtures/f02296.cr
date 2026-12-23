def output(x, y)
  x + y
end

b = {1, 2} || nil
if b
  output(*b)
else
  4
end
