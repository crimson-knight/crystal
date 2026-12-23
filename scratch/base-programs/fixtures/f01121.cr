def bar
  yield if 1 == 2
end

class Foo
  def initialize
    bar do
      @x = 1
    end
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
