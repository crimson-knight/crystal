class Moo(T)
  def moo : T
    1.5
  end
end

class Foo(T) < Moo(Float64)
  def initialize(@x : T)
  end
end

Foo.new(1).moo
