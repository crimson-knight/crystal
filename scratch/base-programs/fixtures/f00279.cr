alias Alias = Int32 -> Void

def foo(&block : Alias)
  yield 1
end

foo do
  1
end
