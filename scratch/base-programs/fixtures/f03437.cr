n = true ? 3 : 3.2
z = if n.is_a?(Float64) || false
  0
else
  n
end
z.to_i!
