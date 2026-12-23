class Foo
  def initialize
    @x = 1
  end

  def foo
    @x = yield
  end
  def value
    @x
  end
end

a = Foo.new
a.foo { 2 }
a.value
