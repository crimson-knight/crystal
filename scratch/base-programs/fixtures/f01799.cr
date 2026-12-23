module Moo(*T)
  def t
    T
  end
end

class Foo(*T)
  include Moo(*T)
end

Foo(Int32, Char).new.t
