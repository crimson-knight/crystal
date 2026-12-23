module Moo
end

class Foo(T)
  include Moo

  def foo
    1
  end
end

p = Pointer(Moo).malloc(1_u64)
p.value = Foo(Int32).new
p.value.foo
