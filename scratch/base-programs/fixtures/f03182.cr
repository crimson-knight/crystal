struct Int32
  def //(other)
    self
  end
end

CONST = (((1 + 2) * 3 &+ 1 &* 3 &- 2) // 2) + 42000

def foo
  CONST
end

foo
