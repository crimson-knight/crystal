module Moo
end

class Foo
  include Moo

  def foo
    1
  end
end

class Bar
  include Moo

  def foo
    'a'
  end
end

p = Pointer(Moo).malloc(1_u64)
p.value = Foo.new
p.value = Bar.new
p.value.foo
