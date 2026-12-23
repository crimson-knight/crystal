require "prelude"

a = 3
while 1
  begin
    buf = uninitialized Int32
    buf + 1
    break if a == 3
  rescue
  end
end
a
