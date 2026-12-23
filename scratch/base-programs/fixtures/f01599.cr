module Moo
  macro bar
    1
  end
end

class Foo
  include Moo

  def foo
    bar
  end
end

Foo.new.foo
