macro foo(x)
  %a = {{x}}
  %a
end

a = 1
foo(2)
foo(3)
a
