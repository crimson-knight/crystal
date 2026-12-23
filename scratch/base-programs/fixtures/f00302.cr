alias Alias = -> Int32 | String
def foo(&block : Alias)
  block
end

foo { 1 }
