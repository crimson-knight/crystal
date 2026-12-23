require "prelude"

a = [1, 2, 3] || [1.5]
n = 0
a.each do |x|
  break if x > 2
  n += x
end
n.to_i
