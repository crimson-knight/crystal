# crystal: strict
counts = Hash(String, UInt8).new
puts counts.size
counts["left"] = 0_u8
counts["right"] = 42_u8
puts counts.size
puts counts["left"]
counts["left"] = 255_u8
puts counts.size
puts counts["left"]
puts counts["right"]
puts "missing" unless counts["center"]?
puts counts.size
