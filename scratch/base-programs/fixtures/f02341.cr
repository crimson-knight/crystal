class Foo(*T)
  def self.foo(x : Union(*T, Bool))
    x
  end
end

Foo(Int32, String).foo(true)
