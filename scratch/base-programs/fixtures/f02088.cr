module Moo
  def moo
    1
  end
end

class Foo
  include Moo
end

class Bar
  include Moo
end

proc = ->(x : Moo) { x.moo }

foo = Foo.new || Bar.new
proc.call(foo)
