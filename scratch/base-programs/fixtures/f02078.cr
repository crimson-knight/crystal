module Moo
  def foo
    1
  end
end

class Foo(T)
  include Moo
end

def func(&block : Moo -> _)
  block
end

foo = Foo(Int32).new
f = func { |moo| moo.foo }
f.call foo
