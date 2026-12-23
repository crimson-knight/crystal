abstract class Foo
  abstract def foo(x : Int32)
end

class Bar < Foo
  def foo(x : Int32)
    1
  end
end

Bar.new.foo(1 || 'a')
