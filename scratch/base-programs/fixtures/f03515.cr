require "prelude"

lib LibC
  fun foo(x : UInt8*)
end

def foo
  yield 1
end

LibC.foo(foo &.to_s)
