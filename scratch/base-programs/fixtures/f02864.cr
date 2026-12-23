lib LibC
  fun exit(Int32) : NoReturn
end

class Object
  def not_nil!
    self
  end
end

struct Nil
  def not_nil!
    LibC.exit(1)
  end

  def to_i!
    0
  end
end

def foo
  key = nil
  if 1 == 2
    yield key.not_nil!
  end
  yield 1
end

extra = nil

foo do |key|
  if 1 == 1
    extra = 1
    extra &+ key
  end
end

extra.to_i!
