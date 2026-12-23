require "prelude"

class Foo
end

class Bar < Foo
end

def foo(&block : Array(Foo) -> Foo)
  block
end

block = foo { |elems| elems[0] }
elems = [Foo.new, Bar.new]
block
