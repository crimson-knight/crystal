require "prelude"

a = 0
continue = true
while continue
  continue = false
  begin
    next
  ensure
    a = 123
  end
end
a
