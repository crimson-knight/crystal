require "prelude"

x = CONST

CONST = foo

def foo
  a = 1
  b = 2
  a &+ b
end

x
