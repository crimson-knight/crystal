struct Number
  def abs
    self
  end
end

class Foo(T)
  def initialize(x : T)
    @x = x
  end

  def each
    yield @x
  end
end

a = Foo.new(1) || Foo.new(1.5)
a.each do |x|
  x.abs
end.to_i!
