class Foo
  macro m
    "test"
  end

  @x = m

  def x
    @x
  end
end

Foo.new.x
