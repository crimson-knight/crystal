class Matrix(N, M)
  def *(other : Matrix(M, P)) : Matrix(N, P) forall P
    Matrix(N, P).new
  end
end

Matrix(3, 2).new * Matrix(2, 4).new
