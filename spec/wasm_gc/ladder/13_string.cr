# crystal: strict
text = String.build do |builder|
  builder << "A"
  builder << "é"
end
puts text
puts text.bytesize
puts text.byte_at(0_u8)
puts text.byte_at(1_u8)
puts text.byte_at(2_u8)
puts "missing" unless text.byte_at?(3_u8)
