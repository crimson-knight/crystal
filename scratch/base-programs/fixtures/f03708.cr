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

foo = ->(x : Moo) { x.moo }
foo.call(Bar.new)
