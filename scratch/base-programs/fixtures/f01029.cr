class Foo(*T)
  def self.t
    T
  end
end

Foo(Int32, Char).t
