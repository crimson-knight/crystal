class Foo(T)
  def initialize(@value : T)
  end
end

class Bar(U) < Foo(U)
end

Bar(Int32).new(25).@value
