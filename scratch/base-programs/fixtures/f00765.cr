def foo(&block : -> Free) forall Free
  yield
  Free
end

foo { 1 }
