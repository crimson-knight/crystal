@[Extern]
struct Foo
  @x = uninitialized Int32

  def x=(@x)
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x = 10
foo.x
