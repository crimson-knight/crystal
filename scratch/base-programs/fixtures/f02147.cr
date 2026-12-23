a = 1 || 'a'
if a.responds_to?(:"+")
  a.to_i32
else
  a.ord
end
