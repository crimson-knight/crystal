# crystal: strict
# Keeps the checked addition on the runtime path.
def successor(value : Int32) : Int32
  value + 1
end

puts successor(-2)
puts 7.0_f64 / 2.0_f64
puts successor(2_147_483_646)
begin
  puts successor(2_147_483_647)
rescue OverflowError
  puts "overflow"
end
