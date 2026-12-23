a = 123
if (1 == 1) && (b = a).is_a?(Char)
  b
else
  a
end
b ? b &+ 1 : 0
