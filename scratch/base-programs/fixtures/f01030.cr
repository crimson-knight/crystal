class Foo(*T)
  def t
    T
  end
end

Foo(Int32, Char).new.t
