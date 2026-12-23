class Foo
  def initialize
    @angle = 0
  end

  def foo
    if 1 == 2
      @angle &+= 1
    else
      @angle &-= 1
    end
  end
end

f = Foo.new
f.foo
