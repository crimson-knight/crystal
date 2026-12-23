require "prelude"

begin
  *a, b, c = [1]
  false
rescue ex : IndexError
  true
end
