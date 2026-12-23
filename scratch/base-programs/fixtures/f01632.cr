macro foo(*y, x)
  { {{y}}, {{x}} }
end

foo 1, x: 'a'
