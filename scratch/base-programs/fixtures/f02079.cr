module Moo(T)
  def foo
    1
  end
end

class Foo(T)
  include Moo(T)
end

def func(&block : Moo(Int32) -> _)
  block
end

foo = Foo(Int32).new
f = func { |moo| moo.foo }
f.call foo
