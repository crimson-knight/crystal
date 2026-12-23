struct Int32
  def self.foo
    1
  end
end

class Matrix(T)
  def self.foo
    T.foo
  end
end

class GeneralMatrix(T) < Matrix(T)
end

GeneralMatrix(Int32).foo
