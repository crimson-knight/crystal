class Foo(X, Y)
  def self.vars
    {X, Y}
  end
end

Foo(*{Int32, Char}).vars
