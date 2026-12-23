struct Tuple
  def foo(&block : *T -> U) forall T, U
    yield self[0], self[1]
    U
  end
end

{1, 'a'}.foo { |x, y| true }
