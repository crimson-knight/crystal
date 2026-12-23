def foo(&block : *{Int32, Int32} -> U) forall U
  tup = {1, 2}
  yield *tup
end

foo do |x, y|
  {x, y}
end
