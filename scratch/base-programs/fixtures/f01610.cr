module Moo(T)
  macro moo
    1
  end
end

class Foo
  include Moo(Int32)

  def foo
    moo
  end
end

Foo.new.foo
