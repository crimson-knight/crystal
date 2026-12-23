abstract class Foo
end

class Bar < Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

ptr = Pointer(Foo.class).malloc(1_u64)
ptr.value = Bar
bar = ptr.value.new(1)
bar.x
