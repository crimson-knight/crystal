class Bar(T)
  def self.new(&block : -> T)
  end

  def to_i!
    0
  end
end

alias Foo = Int32 | Bar(Foo)

def foo(n)
  if n == 0
    1
  else
    foo(n &- 1).as(Foo)
  end
end

foo(2).to_i!
