module Bar(T)
  def t
    {{ T }}
  end
end

class Foo(U)
  include Bar(self)
end

Foo(Int32).new.t
