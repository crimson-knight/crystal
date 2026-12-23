module Moo
end

class Foo(T)
  include Moo

  def foo
    3
  end
end

z = ->(x : Moo) { x.foo }
z.call(Foo(Int32).new)
