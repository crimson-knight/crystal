module Moo
end

class Foo
  include Moo

  def foo
    1
  end
end

class Bar < Foo
  def foo
    2
  end
end

p = Pointer(Moo).malloc(1_u64)
p.value = Bar.new
p.value.foo
