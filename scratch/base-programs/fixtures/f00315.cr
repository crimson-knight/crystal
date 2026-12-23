def foo(&block : {Int32, Char} -> _)
  tup = {1, 'a'}
  block.call tup
end

foo do |x, y|
  {x, y}
end
