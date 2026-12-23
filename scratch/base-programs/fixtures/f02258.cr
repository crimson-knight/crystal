class Foo(T)
  def self.foo(x : Foo(T))
    x
  end
end

Foo.foo(Foo(1).new)
