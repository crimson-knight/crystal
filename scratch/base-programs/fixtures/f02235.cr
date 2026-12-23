class Foo(T)
  def self.foo(&block : T::Baz ->)
  end
end

Foo(Int32 | Float64).foo { 1 + 2 }
