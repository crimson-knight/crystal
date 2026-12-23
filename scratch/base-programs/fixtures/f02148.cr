a = 1 || 'a'
if (b = a).responds_to?(:abs)
  b
else
  2
end
