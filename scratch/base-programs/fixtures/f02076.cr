require "prelude"

class Foo
end

class Bar < Foo
end

def foo(&block : Array(Foo) -> Foo)
  block
end

block = foo { |elems| 1 }
block.call [Foo.new, Bar.new]
