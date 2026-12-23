class Foo(T)
  @foo = T.new

  def foo
    @foo
  end
end

class Bar(T) < Foo(T)
end

class Baz
  def baz
    1
  end
end

Bar(Baz).new.foo.baz
