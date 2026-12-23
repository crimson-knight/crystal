a = 1 || nil
if a && false
  b = 2
elsif a
  b = 3
else
  b = 4
end
b
