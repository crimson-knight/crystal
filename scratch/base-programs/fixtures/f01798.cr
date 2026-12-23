module Moo(*T)
  def t
    T
  end
end

class Foo
  extend Moo(Int32, Char)
end

Foo.t
