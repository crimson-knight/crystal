require "prelude"

class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    2
  end
end

def foo(&block : Array(Foo) -> Foo)
  block
end

block = foo { |elems| Bar.new }
elems = [Bar.new, Foo.new]
bar = block.call elems
bar.foo
