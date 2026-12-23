def foo
  yield({10, 20}, {30, 40})
end

x = 1
y = 2
z = 3
w = 4
foo do |(x, y), (z, w)|
end
x &+ y &+ z &+ w
