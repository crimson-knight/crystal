x = 42
z = if x.is_a?(Int32)
  x
else
  y = x
  ->{ y }
end
z.is_a?(Int32) ? z : 0
