class Foo
  def foo(name)
    name
  end
end

class Bar < Foo
  def foo(*args)
    super
  end
end

Bar.new.foo 1
