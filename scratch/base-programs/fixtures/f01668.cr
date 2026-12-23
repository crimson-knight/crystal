module Moo
  macro global(x)
    1
  end

  def global(x, y)
    'a'
  end
end

class Foo
  include Moo

  def main
    {global(1), global(1, 2)}
  end
end

Foo.new.main
