require "primitives"

a = 1 || 'a'
if a.responds_to?(:"+")
  a
end
