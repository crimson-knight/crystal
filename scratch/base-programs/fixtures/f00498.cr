class Foo
  def initialize(x)
  end
end

class Bar < Foo
  def initialize(x, y)
  end
end

klass = 1 == 1 ? Foo : Bar
klass.new(1)
