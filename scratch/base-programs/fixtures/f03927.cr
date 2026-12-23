a = 1 == 2 ? nil : ->{ 3 }
if a
  a.call
else
  4
end
