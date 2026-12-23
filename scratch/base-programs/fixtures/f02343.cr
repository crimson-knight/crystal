class Foo(*T)
  def self.foo(x : Union(T, *T))
    x
  end
end

Foo(Int32, String).foo({1, ""})
