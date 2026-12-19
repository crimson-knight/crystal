# crystal: strict
list_of_bytes = Array(UInt8).new(2_u8)
puts list_of_bytes.size
list_of_bytes << 0_u8
list_of_bytes << 42_u8
saved_index = 1_u8
puts list_of_bytes.size
puts list_of_bytes[saved_index]
# The third insertion crosses the initial capacity.
list_of_bytes << 255_u8
puts list_of_bytes.size
puts list_of_bytes[0_u8]
puts list_of_bytes[saved_index]
puts list_of_bytes[2_u8]
begin
  puts list_of_bytes[3_u8]
rescue IndexError
  puts "bounds"
end
puts "missing" unless list_of_bytes[3_u8]?
puts list_of_bytes.size
