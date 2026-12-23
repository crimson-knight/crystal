def foo(&block: Int32, Int32 -> )
  yield 1
end

foo { |x| x }
