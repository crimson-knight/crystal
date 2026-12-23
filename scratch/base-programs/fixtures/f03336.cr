require "prelude"

a = 0
while true
  begin
    raise "OH NO"
  rescue
    break
  ensure
    a = 123
  end
end
a
