class Foo
  def set(&@x : Int32 -> Int32)
  end

  def x
    @x
  end
end

Foo.new.x
