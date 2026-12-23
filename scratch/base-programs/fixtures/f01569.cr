class Foo(T)
  def foo
    @foo
  end

  def initialize(@foo : T)
  end
end

class Baz
  def foobar : Foo(Int32)
    {{ @type }}
    Foo.new(2)
  end
end

Baz.new.foobar.foo
