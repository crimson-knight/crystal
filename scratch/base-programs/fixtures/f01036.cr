class Foo(A, *T, B)
  def t
    {A, T, B}
  end
end

class Bar(*T) < Foo(String, *T, Float64)
end

Bar(Int32, Char).new.t
