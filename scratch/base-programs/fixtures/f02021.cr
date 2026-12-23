private class Foo
  @x = 1

  def x
    @x
  end
end

macro foo
  Foo.new.x
end

foo
