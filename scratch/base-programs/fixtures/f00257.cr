def foo(&block)
  yield 1
end

foo do |x|
  x + 1
end
