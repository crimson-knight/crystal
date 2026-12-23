class Foo(T)
end

class Bar(U) < Foo(U)
  def t
    {{ T == 7 ? 1 : 2 }}
  end
end

Bar(7).new.t
