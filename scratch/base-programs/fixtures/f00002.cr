abstract class Foo
  abstract def foo
end

class Bar < Foo
  def foo
    1
  end
end

class Baz < Bar
end

p = Pointer(Foo).malloc(1_u64)
p.value = Bar.new
p.value = Baz.new
p.value.foo
