def foo(&block : {Int32, Int32} ->)
  yield({1, 2})
end

def bar(x)
  x
end

foo do |*x|
  bar(*x)
end
