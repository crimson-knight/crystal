module Moo(A, *T, B)
  def t
    {A, T, B}
  end
end

class Foo
  include Moo(Int32, Float64, Char, String)
end

Foo.new.t
