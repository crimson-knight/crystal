class Foo(T)
end

struct Float64
  def /(other : Foo(_))
    'a'
  end
end

1.5 / Foo(Int32).new
