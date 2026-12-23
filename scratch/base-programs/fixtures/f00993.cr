class Foo(T)
  def t1
    T
  end
end

class Bar < Foo(Int32)
end

class Baz(T) < Bar
  def t2
    T
  end
end

baz = Baz(Float64).new
baz.t2
