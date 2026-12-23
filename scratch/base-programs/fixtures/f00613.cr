lib LibC
  alias F = Int32 -> Int32
end

def foo(&block : LibC::F)
  block
end

foo { |x| x + 1 }
