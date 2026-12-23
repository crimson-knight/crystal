module Moo(T)
end

class Foo(T)
  def initialize(@x : T)
  end

  def foo : T
    @x
  end
end

Foo.new(1).foo
