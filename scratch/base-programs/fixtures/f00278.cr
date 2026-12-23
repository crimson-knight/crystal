def foo(&block : Int32 -> Void)
  yield 1
end

foo do
  1
end
