def foo(**options)
  options[:x] &- options[:y]
end

foo x: 10, y: 3
