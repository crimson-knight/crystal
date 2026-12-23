class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

->(s : Foo) { s.x }
