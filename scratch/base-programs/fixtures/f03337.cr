require "prelude"

a = 0
while true
  begin
  rescue
  else
    break
  ensure
    a = 123
  end
end
a
