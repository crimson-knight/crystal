@[Extern]
struct Foo
  @x = uninitialized Int32

  def x
    'a'
  end
end

Foo.new.x
