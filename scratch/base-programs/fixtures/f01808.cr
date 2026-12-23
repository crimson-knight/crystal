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
    'a'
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
mooer = Mooer.new(Bar(Int32).new)
mooer.moo
