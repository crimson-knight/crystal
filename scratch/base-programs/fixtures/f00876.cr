@[Flags]
enum Foo
  A
  B

  def foo
    self
  end
end

Foo::A.foo
