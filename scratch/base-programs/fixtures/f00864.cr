enum Foo
  A
  B
end

enum Foo
  def foo
    1
  end
end

Foo::A.foo
