module Foo
end

class Bar
  include Foo
end

def foo(*x : _)
  'a'
end

def foo(x : Foo)
  true
end

foo(Bar.new)
