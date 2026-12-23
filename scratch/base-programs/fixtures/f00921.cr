require "prelude"

begin
  raise "hey"
  n = 3
ensure
  p n
end
n
