class Foo(*T)
  def self.foo(x : Union(*T))
    x
  end
end

Foo(Int32 | Bool, Int32 | String, Int32 | Char).foo(1)
