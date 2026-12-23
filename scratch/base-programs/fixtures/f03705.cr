module Foo
end

class Bar
  include Foo

  def foo
    1
  end
end

def foo(x)
  x.foo
end

p = Pointer(Foo).malloc(1_u64)
p.value = Bar.new
foo p.value
