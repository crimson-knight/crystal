class Foo(T)
  def t
    T
  end
end

class Bar(U) < Foo(U)
end

Bar(Int32).new.t
