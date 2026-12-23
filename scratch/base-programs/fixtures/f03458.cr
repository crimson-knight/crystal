require "prelude"
a = 1
a = [1.1]
a = [5]

if a.is_a?(Enumerable)
  a[0]
else
  0
end.to_i
