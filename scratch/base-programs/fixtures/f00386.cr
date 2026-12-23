class Foo(T)
  def self.foo(x : T, y : T)
  end
end

Foo(Int32).foo(x: 1, y: 'a')
