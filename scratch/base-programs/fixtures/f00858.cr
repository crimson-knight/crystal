struct Enum
  def foo
    1
  end
end

enum Foo
  A = 1
end

Foo::A.foo
