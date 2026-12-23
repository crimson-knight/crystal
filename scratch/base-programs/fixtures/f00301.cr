def foo(&block : -> Int32 | String)
  block
end

foo { 1 }
