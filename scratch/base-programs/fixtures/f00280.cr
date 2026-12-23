alias Alias = Void

def foo(&block : -> Alias)
  yield
end

foo do
  1
end
