class Foo
  protected def foo
    1
  end
end

class Bar < Foo
end

class Baz < Foo
  def baz
    Bar.new.foo
  end
end

Baz.new.baz
