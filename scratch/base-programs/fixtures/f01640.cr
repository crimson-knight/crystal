module Bar(T)
  def t
    {{ T }}
  end
end

class Foo(U)
  include Bar(U)
end

Foo(Int32).new.t
