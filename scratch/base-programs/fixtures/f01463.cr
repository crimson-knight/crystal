a = 1 || 'a'
if a.is_a?(Int32)
  a.to_i32
else
  a.ord
end
