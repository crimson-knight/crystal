class Foo1
  def foo : self
    self
  end
end

class Foo2 < Foo1
end

class Bar
  def initialize
    @x = Foo2.new
  end

  def bar
    @x = @x.foo
  end
end

Bar.new.bar
