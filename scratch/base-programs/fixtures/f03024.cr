abstract class Base
  def initialize
    @value = 1
  end
end

class Foo(T) < Base
  @target : Nil

  def foo
    @target
  end
end

class Bar < Base
  def foo
  end
end

ex = Foo(Int32).new || Bar.new
ex.foo
