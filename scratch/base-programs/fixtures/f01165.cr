class Gen(*T)
end

class Foo(*T)
  @x : Gen(*T)

  def initialize(@x : Gen(*T))
  end

  def x
    @x
  end
end

Foo.new(Gen(Int32, String).new).x
