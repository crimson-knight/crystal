macro foo(x)
  %a = {{x}} &+ 10
  %a
end

a = 1
z = foo(2)
w = foo(3)
a &+ z &+ w
