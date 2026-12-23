struct NamedTuple
  def foo(other : self)
  end

  def foo(other)
  end
end

tup1 = {a: 1}
tup2 = {b: 1}
tup1.foo(tup2)
