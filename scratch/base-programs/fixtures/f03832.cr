@[Extern(union: true)]
struct Foo
  @x = 1.0_f32
  @y = uninitialized UInt32

  def y
    @y
  end
end

f = Foo.new
(pointerof(f).as(Void*) + offsetof(Foo, @y).to_i64).as(UInt32*).value == f.y
