class Parent; end
class Child < Parent; end

abstract class Foo
  abstract def foo(x : Child)
end

class Bar < Foo
  def foo(x : Parent)
  end
end
