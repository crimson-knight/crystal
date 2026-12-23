class U
end

def foo(&block : -> U) forall U
  block
  U
end

foo { 1 }
