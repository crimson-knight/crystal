class Foo(T)
  def t
    T
  end
end

class Bar < Foo(Int32)
end

Bar.new.t
