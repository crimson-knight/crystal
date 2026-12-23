module Moo
end

class Foo
  include Moo
end

class Bar < Foo
end

def foo(x : Int32)
  1
end

def foo(x)
  234
end

m = Bar.new.as(Moo)
a = m || 1
foo(a)
