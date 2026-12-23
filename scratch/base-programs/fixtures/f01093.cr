module Moo
end

class Foo
end

class Bar < Foo
  include Moo
end

class Baz < Foo
  include Moo
end

def foo(x : Foo)
  1
end

x = Bar.new.as(Moo)
if x.is_a?(Bar) || x.is_a?(Baz)
end
foo(x)
