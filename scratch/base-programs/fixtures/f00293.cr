def foo(&block : -> Int32)
  yield

  foo do
    1
  end
end

foo { 1 }
