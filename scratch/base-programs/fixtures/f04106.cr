abstract struct Foo
end

struct Bar < Foo
  def initialize
    @x = 1
  end

  def x
    @x
  end
end

struct Baz < Foo
  def initialize
    @x = 2
  end

  def x
    @x
  end
end

ptr = Pointer(Foo).malloc(1_u64)
ptr.value = Baz.new
ptr.value = Bar.new
ptr.value.x
