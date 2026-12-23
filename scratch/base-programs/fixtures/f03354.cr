require "prelude"

def foo
  a = 1 || ""
  a.as(String)
end

begin
  foo
  "bad"
rescue ex : TypeCastError
  "good"
end
