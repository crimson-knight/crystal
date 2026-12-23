lib LibC
  fun srand(x : UInt32) : Void
end

def foo
  LibC.srand(0_u32)
end

foo
