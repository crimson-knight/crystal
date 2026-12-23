class Foo(T)
  def foo
    1
  end
end

class Bar(T) < Foo(T)
  def foo
    1
  end
end

class Qux(T) < Bar(T)
  def foo
    'a'
  end
end

class Baz
  def initialize(@foo : Foo(Int32))
  end

  def foo
    @foo.foo
  end
end

baz = Baz.new(Bar(Int32).new)
baz.foo

baz = Baz.new(Qux(Int32).new)
baz.foo
