a = {x: 1.5}
b = {x: {22.0, 20.0} }
c = b || a
v = c[:x]
if v.is_a?(Float64)
  10
else
  v[0].to_i! &+ v[1].to_i!
end
