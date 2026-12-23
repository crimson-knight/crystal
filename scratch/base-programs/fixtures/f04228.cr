require "prelude"

abstract class Foo
end

class Bar < Foo
  def foo
    123
  end
end

p = Pointer(Foo.class).malloc(1_u64)
p.value = Bar
p.value.new.foo
