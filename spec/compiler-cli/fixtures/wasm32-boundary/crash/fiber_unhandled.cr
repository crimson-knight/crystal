spawn { raise ArgumentError.new("unhandled in a fiber") }
Fiber.yield
puts "main continued"
