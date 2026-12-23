require "prelude"

a = 0
b = 0
begin
  while true
    begin
      break
    ensure
      a += 1
    end
  end
  b = a
ensure
  a += 1
end
b
