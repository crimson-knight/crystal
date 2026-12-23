def foo(x, **args)
  x &- args[:y] &* args[:z]
end

foo y: 20, z: 30, x: 1000
