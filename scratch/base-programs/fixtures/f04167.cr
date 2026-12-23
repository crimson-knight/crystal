class Foo
  @x : Int32 = 42

  def x
    @x
  end
end

Foo.new.x
