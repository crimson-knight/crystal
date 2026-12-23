class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

->(f : Foo) do
  {Foo.new(f.x), 0}
end
