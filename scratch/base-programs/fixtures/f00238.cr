def foo(&block: Int32 -> )
  yield (1 || 1.5)
end

foo {}
