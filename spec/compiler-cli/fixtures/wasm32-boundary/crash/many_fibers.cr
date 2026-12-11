# Spawns fibers that stay alive (each waits on one channel), 50 at a time,
# and prints how many are alive after each batch, so the last line says how
# many live fibers the module held. It stops at 5,000 or at the first error.
release = Channel(Nil).new
alive = 0
begin
  while alive < 5_000
    50.times do
      spawn { release.receive }
      alive += 1
    end
    Fiber.yield
    STDOUT.puts "alive #{alive}"
    STDOUT.flush
  end
  STDOUT.puts "held every fiber"
rescue error
  STDOUT.puts "stopped at #{alive}: #{error.class}: #{error.message}"
end
STDOUT.flush
