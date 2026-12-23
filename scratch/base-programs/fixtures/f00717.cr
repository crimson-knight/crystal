class Foo
  def foo(x : Int32)
    x + 1
  end
end

class Bar < Foo
  def foo(x : Int32)
    x + 2
  end
end

Bar.new.foo("hello")
