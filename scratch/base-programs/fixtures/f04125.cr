class Base
  def foo(x)
    1.5
  end
end

class Foo(T) < Base
  def foo
    super(1)
  end
end

Foo(Int32).new.foo
