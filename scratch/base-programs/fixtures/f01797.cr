module Moo(*T)
  def t
    T
  end
end

class Foo
  include Moo(Int32, Char)
end

Foo.new.t
