class Foo
  def initialize
    if 1 == 2
      @x = 1
    end
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
