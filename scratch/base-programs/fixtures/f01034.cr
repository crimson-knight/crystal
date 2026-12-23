class Foo(*T, R)
  def t
    {T, R}
  end
end

Foo(Int32, Float64, Char).new.t
