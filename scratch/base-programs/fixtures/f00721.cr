def f(a : Int32, b : Int32)
  true
end

def f(b : Int32, a : Nil)
  'x'
end

a = 1 || nil
f(a: a, b: 2)
