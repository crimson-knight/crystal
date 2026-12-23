module Moo
end

class Foo(T)
  include Moo

  def foo
    'a'
  end
end

z = ->(x : Moo) { x.foo }
z.call(Foo(Int32).new)
