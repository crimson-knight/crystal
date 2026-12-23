class Foo(T)
end

class Bar(U) < Foo(U)
  def u
    U
  end
end

Bar(Int32).new.u
