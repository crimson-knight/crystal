def foo(z : Int32, x = __LINE__)
  x
end

def foo(z : String)
  1
end

a = 1 || "hello"
foo(a)
