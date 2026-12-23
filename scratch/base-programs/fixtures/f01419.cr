class Gen(T)
end

struct A < Number
  def hash(hasher)
    hasher
  end

  def to_s(io : IO)
  end
end

class Foo
  @foo = Gen(Int32 | A).new
end

Foo.new.@foo
