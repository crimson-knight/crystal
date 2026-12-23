class Foo(T)
  def initialize(@value : T)
  end
end

class Bar(T) < Foo(T)
end

Bar.new(25).@value
