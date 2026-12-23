class Foo
  def foo(x : Int32)
  end
end

class Bar < Foo
  def foo
  end
end

Bar.new.foo(1.5)
