macro foo(x, *, y)
  { {{x}}, {{y}} }
end

foo 10, y: 'a'
