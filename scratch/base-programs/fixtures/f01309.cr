class Foo
  def initialize
    @x = Pointer(Int32).malloc(1_u64)
  end

  def x
    @x
  end
end

Foo.new.x
