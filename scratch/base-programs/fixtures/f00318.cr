def foo(&block : {Int32, Char, Bool} -> _)
  tup = {1, 'a', true}
  block.call tup
end

foo do |x, y|
  {x, y}
end
