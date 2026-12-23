def foo(**options : Int32)
  true
end

def foo(**options : Char)
  "foo"
end

x1 = foo x: 'a', y: 'b'
x2 = foo x: 1, y: 2
{x1, x2}
