def foo(&block: Int32 -> )
  a = 1
  while true
    yield a
    a = 1.5
  end
end

foo {}
