def foo(*args, **options)
  (args[0] &- args[1] &* options[:z]) &* options[:w]
end

foo 1000, 20, z: 30, w: 40
