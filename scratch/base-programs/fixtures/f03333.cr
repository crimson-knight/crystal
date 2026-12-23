require "prelude"

a = 0
while true
  begin
    break
  ensure
    a = 123
  end
end
a
