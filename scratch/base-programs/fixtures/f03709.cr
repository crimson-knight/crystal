module Moo
  def moo
    1
  end
end

class Foo
  include Moo
end

struct Bar
  include Moo
end

foo = ->(x : Moo) { x }
foo.call(Foo.new)
foo.call(Bar.new)
