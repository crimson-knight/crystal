require "prelude"

begin
  (1 || "foo").as(String)
  2
rescue e : TypeCastError
  42
rescue e : Exception
  0
end
