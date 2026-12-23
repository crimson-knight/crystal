module Foo(T)
end

class Bar1
  include Foo(Int32)
end

class Bar2
  include Foo(Int32)
end

def foo(x : Foo(Int32))
  'a'
end

def foo(x : Bar1 | Bar2)
  true
end

foo(Bar1.new)
