struct Int64
  def foo
    to_u64!
  end
end

a = 1_i64
a.foo.to_i!
