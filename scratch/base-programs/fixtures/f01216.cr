class Foo
  def initialize
    @x = offsetof(Bar, @x)
  end

  def x
    @x
  end
end

struct Bar
  @x = 0
end

Foo.new.x
