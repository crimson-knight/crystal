class Foo
  @x : Int64 = 10

  def x
    @x
  end
end

Foo.new.x
