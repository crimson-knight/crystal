class Var(T)
  def initialize(x : T)
    @x = x
  end

  def each
    yield @x
  end
end

class Foo
  def bar
    1
  end
end

class Bar < Foo
  def bar
    2
  end
end

a = Var.new(Foo.new) || Var.new(Bar.new)
a.each do |x|
  x.bar
end
