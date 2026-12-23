class Foo(R, *T)
  @x : Proc(*T, R)

  def initialize(@x : Proc(*T, R))
  end

  def x
    @x
  end
end

Foo.new(->(x : Int32, y : String) { true }).x
