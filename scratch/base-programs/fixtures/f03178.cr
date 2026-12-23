require "prelude"

z = pointerof(FOO).value
FOO = begin
  a = 10
  a
end
z
