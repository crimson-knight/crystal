module Moo(T)
  def foo
    1
  end
end

class Foo
  include Moo(Int32)
end

class Bar
  include Moo(Int32)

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

mooer = Mooer.new(Foo.new)
x = mooer.moo

mooer = Mooer.new(Bar.new)
y = mooer.moo

x &+ y
