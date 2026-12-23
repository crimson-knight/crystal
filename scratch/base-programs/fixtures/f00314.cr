def foo(&block : {Int32, Int32} -> _)
  yield({1, 2})
end

foo do |x, y|
  x + y
end
