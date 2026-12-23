class Foo(T)
  def self.foo(x : T)
  end
end

Foo(Int32).foo('a')
