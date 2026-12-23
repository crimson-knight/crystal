class Foo(T)
  def initialize(@value : T)
  end
end

class Bar(U) < Foo(U)
end

Bar.new(25).@value
