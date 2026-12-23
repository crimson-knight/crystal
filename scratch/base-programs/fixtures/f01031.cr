class Foo(*T)
  def self.t
    T
  end
end

class Bar(*T) < Foo(*T)
end

Bar(Int32, Char).t
