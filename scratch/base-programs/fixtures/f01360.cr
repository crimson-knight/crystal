class Foo(N)
end

class Bar(T)
  def initialize
    @x = Foo(sizeof(T)).new
  end
end

Bar(Int32).new
