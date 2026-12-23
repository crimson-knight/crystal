require "prelude"

a = 1
x = nil

while a < 10
  if a == 1
    x.not_nil!
  else
    b = "hello"
  end

  b.size

  b = nil

  x = 1
  a += 1
end
