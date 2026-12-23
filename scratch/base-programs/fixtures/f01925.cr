abstract class Foo
  def foo
    @foo
  end
end

class Bar < Foo
  def initialize
    @foo = 1
  end
end

class Baz < Foo
end

p = Pointer(Foo).malloc(1_u64)
p.value = Bar.new
p.value = Baz.new
p.value.foo + 1
