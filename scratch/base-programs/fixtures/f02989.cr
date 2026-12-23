class Foo
  def foo
    foo2
  end

  def foo2
    1
  end
end

class Bar < Foo
end

Bar.new.foo
