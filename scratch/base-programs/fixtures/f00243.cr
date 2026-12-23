def foo(&block: Int32 -> Float64)
  yield 1
end

a = 10.5
while true
  foo { a }
  a = 1
end
