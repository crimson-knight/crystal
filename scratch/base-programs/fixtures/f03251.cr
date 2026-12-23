def foo(x : Int32)
  yield
  1.0
end

def foo(x : Int64)
  yield
  1.0
end

foo(1 || 1_i64) do
  break
end
