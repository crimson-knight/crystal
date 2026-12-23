class Foo
  def set(@x = 1)
  end

  def x
    @x
  end
end

Foo.new.x
