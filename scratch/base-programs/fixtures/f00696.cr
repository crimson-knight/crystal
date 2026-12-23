require "prelude"

def foo(x : Int32 | Float64)
  x.abs
  1
end

def foo(x : Char)
  x.ord
  'a'
end

foo 1 || 1.5 || 'a'
