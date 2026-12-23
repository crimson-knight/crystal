module Moo(*T)
  def t
    T
  end
end

class Foo(*T)
  extend Moo(*T)
end

Foo(Int32, Char).t
