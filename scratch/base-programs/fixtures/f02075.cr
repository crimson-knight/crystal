require "prelude"

class Foo
end

class Bar < Foo
  getter value

  def initialize(@value : Int32)
  end
end

def foo(&block : Array(Foo) -> Foo)
  block
end

block = foo { |elems| Bar.new(elems[0].as(Bar).value) }
elems = [Foo.new, Bar.new(1)]
block
