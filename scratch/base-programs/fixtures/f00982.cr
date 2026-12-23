class Foo(T)
end

class Bar(U) < Foo(U)
  def t
    T
  end
end

Bar(Int32).new.t
