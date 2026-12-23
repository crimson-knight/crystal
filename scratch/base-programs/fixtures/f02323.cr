struct Tuple(*T)
  def self.foo(*args : *T)
  end
end

Tuple(Int32, Char).foo(1, true)
