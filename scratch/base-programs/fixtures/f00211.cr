abstract class Foo
end

class Bar < Foo
  def foo(x : Int64)
    x
  end

  def foo(*xs : Int64)
    xs
  end
end

class Baz < Foo
  def foo(x : Int64)
    x
  end

  def foo(*xs : Int64)
    xs
  end
end

Baz.new.as(Foo).foo(1)
