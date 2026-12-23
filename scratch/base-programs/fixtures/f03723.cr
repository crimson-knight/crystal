require "prelude"

module Moo(T)
  def moo
    0
  end
end

module Moo2(T)
  include Moo(T)
end

class Foo
  include Moo2(Char)
end

class Bar < Foo
  def moo
    10
  end
end

struct Baz
  include Moo(Char)
end

bar = Bar.new.as(Int32 | Moo(Char))
bar.as(Moo(Char)).moo
