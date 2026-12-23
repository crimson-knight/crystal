class Base
  def some(other : self)
    false
  end

  def some(other)
    false
  end
end

class Foo(T) < Base
  def some(other : Foo)
    true
  end
end

a = Foo(Int32).new
b = Foo(Int32).new || Foo(Int32 | Nil).new || true
a.some(b)

c = Foo(Int32).new
c.some(c)
