def foo(&block : -> T) forall T
  block
end

f = foo do
  if 1 == 1
    next 1
  end

  next 1.5
end

f.call
