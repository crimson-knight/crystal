module Moo(T)
  def foo
    1
  end
end

class Foo(T)
  include Moo(T)
end

class Bar(T)
  include Moo(T)

  def foo
    2
  end
end

class Mooer
  def initialize(@moo : Moo(Int32))
  end

  def moo
    @moo.foo
  end
end

mooer = Mooer.new(Foo(Int32).new)
x = mooer.moo

mooer = Mooer.new(Bar(Int32).new)
y = mooer.moo

x &+ y
