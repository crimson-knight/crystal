@[Extern(union: true)]
struct Foo
  @x = uninitialized Int32
  @y = uninitialized Float32

  def foo
    @x = 1
    @y = 1.5_f32
    @x
  end
end

Foo.new.foo
