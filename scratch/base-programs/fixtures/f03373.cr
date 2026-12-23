@[Extern]
struct Foo
  @y = uninitialized Float64
  @x = uninitialized Int32

  def foo
    @x = 42
    @x
  end
end

Foo.new.foo
