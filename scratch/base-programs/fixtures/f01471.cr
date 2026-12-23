module Moo
end

struct Int32
  def foo
    true
  end
end

class Foo
  include Moo
end

a = 1 == 1 ? 1 : Foo.new.as(Moo)
unless a.is_a?(Moo)
  a.foo
else
  false
end
