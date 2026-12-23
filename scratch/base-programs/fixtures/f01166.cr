class Foo(*T)
  @x : Tuple(*T)

  def initialize(@x : Tuple(*T))
  end

  def x
    @x
  end
end

Foo.new({1, ""}).x
