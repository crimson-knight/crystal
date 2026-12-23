def foo(&block : -> T) forall T
  block
end

f = foo do
  if 1 == 1
    next 10
  end

  next 20
end

f.call
