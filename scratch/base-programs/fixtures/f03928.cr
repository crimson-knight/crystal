a = 1 == 1 ? nil : ->{ 3 }
if a
  a.call
else
  4
end
