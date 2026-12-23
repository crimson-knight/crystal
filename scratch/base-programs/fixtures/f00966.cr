@[Extern(union: true)]
struct Foo
  @x = uninitialized Int32

  def x
    @x
  end
end

Foo.new.x
