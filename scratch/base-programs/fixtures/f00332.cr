def foo(&block : Int32 ->)
  yield 1
end

def bar(x)
  x
end

foo do |*x|
  bar(*x)
end
