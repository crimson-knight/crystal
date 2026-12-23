class Foo
  def initialize
    @a = 1
    @b = 2
  end
  def value
    p = pointerof(@a)
    p += 1_i64
    p.value
  end
end
Foo.new.value
