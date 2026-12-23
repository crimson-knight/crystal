def foo(&block: Int32 -> Float64)
  yield 1
end

foo { 'a' }
