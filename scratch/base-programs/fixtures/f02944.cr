struct Nil; def to_i!; 0; end; end

struct Int32
  def foo
    self
  end
end

a = -1 || 'a'
case a
when Int32
  a.foo
when Char
  a.ord
end.to_i!
