struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

x = if 1 == 2
      Foo.new(2)
    else
      Foo.new(1)
    end
x.x
