class Foo
  macro m
    "test"
  end

  @x : String = m

  def x
    @x
  end
end

Foo.new.x
