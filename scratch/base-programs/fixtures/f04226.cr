module Moo
end

abstract class Foo
end

class Bar < Foo
  include Moo
end

class Baz < Foo
  include Moo
end

def foo(x : Moo)
  p = Pointer(Foo).malloc(1_u64)
  p.value = x
  p.value.object_id
end

def foo(x)
  0_u64
end

reference = Bar.new || Baz.new
reference.object_id == foo(reference)
