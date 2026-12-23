i = 0
x = 0

while i < 10
  i &+= 1
  next if i.unsafe_mod(2) == 0
  x &+= i
end
x
