# Ordinary mode keeps yield and nonlocal break on the compiler path under test.

# Yields five positions unless the caller stops early.
def visit_positions(& : UInt8 -> Nil) : Nil
  position = 0_u8
  while position < 5_u8
    yield position
    position += 1_u8
  end
  puts "exhausted"
end

visit_positions do |position|
  next if position == 1_u8
  break if position == 3_u8
  puts position
end
puts "stopped"
