require "prelude"

lib LibC
  fun foo : NoReturn
end

begin
  1
ensure
  LibC.foo
end
