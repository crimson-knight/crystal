require "prelude"
a = 0
10.times do
  a += 1
  break if a > 5
end
a
