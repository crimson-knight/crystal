require "prelude"

@[Raises]
fun foo(x : Int32) : -> Int32
  -> { x }
end

begin
  foo(1)
rescue
  true
else
  false
end
