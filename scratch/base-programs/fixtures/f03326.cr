require "prelude"

x = 0
f = -> { raise "Foo" if 1 == 1 }
begin
  f.call
rescue
  x = 1
end
x
