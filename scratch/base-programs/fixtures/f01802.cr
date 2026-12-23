module Moo(A, *T, B)
  def t
    {A, T, B}
  end
end

class Foo(*T)
  include Moo(Int32, *T, String)
end

Foo(Float64, Char).new.t
