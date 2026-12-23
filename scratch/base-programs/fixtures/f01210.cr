class Foo
  def set(&@x)
  end

  def x
    @x
  end
end

Foo.new.x
