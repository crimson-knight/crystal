@[Extern(union: true)]
struct Foo
  @x = uninitialized Int32
  @y = uninitialized Float32

  def x=(@x)
  end

  def x
    @x
  end

  def y=(@y)
  end
end

foo = Foo.new
foo.x = 1
foo.y = 1.5_f32
foo.x
