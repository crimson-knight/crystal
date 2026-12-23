require "prelude"

begin
  a, b = [1, 2, 3]
  4
rescue ex : Exception
  raise ex unless ex.message == "Multiple assignment count mismatch"
  5
end
