class Foo
  A = 1
  @x = A

  def x
    @x
  end
end

Foo.new.x
