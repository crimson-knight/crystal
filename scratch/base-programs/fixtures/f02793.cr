def foo(mode : Int64, x : Int32)
  10
end
def foo(mode : Int64, x : String)
  20
end
foo(1, "a" || 1)
