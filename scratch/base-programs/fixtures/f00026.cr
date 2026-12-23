class Parent(T); end
class Child(T) < Parent(T); end

abstract class Foo
  abstract def foo(x : Child(Int32))
end

class Bar < Foo
  def foo(x : Parent(Int32))
  end
end
