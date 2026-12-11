# Allocates 16 MiB byte buffers, keeping each one, and prints the total it
# will hold before each allocation and the total it holds after, so the last
# lines before an abort or a hang say how far the heap grew. It stops at
# 4 GiB, the end of wasm32's address space.
list_of_buffers = [] of Bytes
held_mebibytes = 0
step_mebibytes = 16
while held_mebibytes < 4096
  STDOUT.puts "allocating #{held_mebibytes + step_mebibytes}"
  STDOUT.flush
  list_of_buffers << Bytes.new(step_mebibytes * 1024 * 1024)
  held_mebibytes += step_mebibytes
  STDOUT.puts "held #{held_mebibytes}"
  STDOUT.flush
end
STDOUT.puts "held every step"
