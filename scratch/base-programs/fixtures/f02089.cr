module Moo
  def moo
    1
  end
end

class Foo
  include Moo
end

class Bar < Foo
end

proc = ->(x : Moo) { x.moo }

foo = Foo.new || Bar.new
proc.call(foo)
