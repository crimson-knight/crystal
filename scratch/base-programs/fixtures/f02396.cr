class Foo(N)
  def self.foo
    x = uninitialized Char[N]
    x
  end
end

Foo(1).foo
