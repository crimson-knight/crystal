abstract class Foo
end

class Bar < Foo
  def foo(x : UInt8)
    2
  end
end

class Baz < Foo
  def foo(x : UInt8)
    3
  end
end

Bar.new.as(Foo).foo(1)
