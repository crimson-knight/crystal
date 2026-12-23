class Foo(*T)
  def t
    T
  end
end

class Bar(*T) < Foo(*T)
end

Bar(Int32, Char).new.t
