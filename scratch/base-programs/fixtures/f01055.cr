module Moo
end

abstract class Foo(T)
  include Moo

  def call
    T.as(Int32.class)
  end
end

class Bar(T) < Foo(T)
end

class MooHolder
  def initialize(@moo : Moo)
  end
end

moo = MooHolder.new(Bar(Int32).new)
moo.@moo.call
