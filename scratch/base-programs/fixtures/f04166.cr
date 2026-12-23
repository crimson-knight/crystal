class Foo
  @x : Int32 = begin
    a = 1
    a
  end

  def x
    @x
  end
end

Foo.new.x
