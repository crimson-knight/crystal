class Foo
  def initialize
    @var = 0
  end

  def foo
    @var = 1
    bar
    @var
  end

  def bar
    @var = 2
  end
end

foo = Foo.new
foo.foo
