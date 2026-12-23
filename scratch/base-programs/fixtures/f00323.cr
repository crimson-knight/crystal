struct Int
  def foo(&block : self ->)
    yield self
  end
end

(1 || 1_i64).foo do |x|
  x
end
