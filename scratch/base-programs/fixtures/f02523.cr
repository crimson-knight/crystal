class Object
  def foo
    self
  end
end

abstract class Parent
end

class Child(T) < Parent
  @buffer = uninitialized T

  def bar
    @buffer.foo
  end
end

class Foo(U)
  @x = Child(U | Char).new
end

Child(Int32).new.as(Parent).bar
