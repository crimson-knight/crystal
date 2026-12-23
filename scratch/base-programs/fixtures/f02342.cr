class Foo(*T)
  def self.foo(x : Union(*T, Char, Bool))
    x
  end
end

Foo(Int32, String).foo(1)
