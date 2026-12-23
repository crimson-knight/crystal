class Foo
  def initialize
    @foo = 1
  end

  def bar=(bar : Int32)
    @bar = bar
  end

  def bar
    @bar
  end

  def foo
    @foo
  end
end

f = Foo.new
f.bar = 1
f.foo
