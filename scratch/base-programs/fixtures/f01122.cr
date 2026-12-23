def bar
  yield if 1 == 2
end

class Foo
  def initialize
    @x = 1
    bar do
      @x = 2
    end
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
