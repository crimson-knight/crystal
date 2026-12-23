class Foo(T)
  def initialize(@x : T)
  end

  def x
    @x
  end
end

Foo.new(nil).x
