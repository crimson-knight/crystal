require "prelude"

module Moo
  def moo
    0
  end
end

module Moo2
  include Moo
end

class Foo
  include Moo2
end

class Bar < Foo
  def moo
    10
  end
end

struct Baz
  include Moo
end

bar = Bar.new.as(Int32 | Moo)
bar.as(Moo).moo
