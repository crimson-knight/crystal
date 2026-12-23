class Foo(A, *T, R)
  def t
    {A, T, R}
  end
end

Foo(Int32, Float64, Char).new.t
