class Parent
end

class Child < Parent
end


abstract class Foo
  abstract def foo : Parent
end

class Bar < Foo
  def foo : Child
    Child.new
  end
end

Bar.new.foo
