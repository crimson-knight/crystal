alias Alias = Int32 -> Int32

def foo(&block : Alias)
  block.call(1)
end

foo do |x|
  x + 1
end
