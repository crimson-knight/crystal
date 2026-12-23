class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    2
  end
end

class Gen(T)
  def self.cast(x)
    x.as?(T)
  end
end

f = Gen(Foo).cast(Foo.new)
f ? f.foo : 10
