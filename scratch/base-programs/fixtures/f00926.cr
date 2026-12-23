require "prelude"

a = 1
begin
  raise "OH NO"
rescue a
  a
end
a
