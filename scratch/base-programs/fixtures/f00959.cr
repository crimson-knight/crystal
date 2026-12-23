@[Extern]
struct Foo
  @x = uninitialized Int32

  def initialize(@x)
  end

  def foo
    @x
  end
end

Foo.new(1).foo
