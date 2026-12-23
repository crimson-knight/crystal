abstract class Foo
  def foo
    bar
  end
end

class Bar < Foo
  protected def bar
    1
  end
end

class Baz < Foo
  protected def bar
    1.5
  end
end

(Bar.new || Baz.new).foo
