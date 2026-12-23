class Gen(T)
  def self.t
    T
  end
end

class Bar < Gen(self)
end

Bar.t
