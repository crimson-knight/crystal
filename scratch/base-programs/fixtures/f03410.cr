class Foo(T)
end

class Bar(U) < Foo(U)
  def t
    T
  end
end

Bar(7).new.t
