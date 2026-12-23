def foo(&block : -> U)
  block.call
end

foo do |x|
  x.to_f
end
