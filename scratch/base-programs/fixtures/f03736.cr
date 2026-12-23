require "prelude"

begin
  a, *b, c = [1]
  false
rescue ex : IndexError
  ex.message == "Multiple assignment count mismatch"
end
