class Foo
  @x = 1

  def x
    @x
  end
end

foo = Foo.new
a = foo.x
b = a &* 2
