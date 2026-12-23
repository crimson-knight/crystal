class Foo(T)
  def t1
    T
  end
end

class Bar < Foo(Int32)
end

class Baz(T) < Bar
end

baz = Baz(Float64).new
baz.t1
