macro foo(x, *y, z = true)
  { {{x}}, {{y}}, {{z}} }
end

foo 1, 'a'
