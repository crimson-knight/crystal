module FooBar
  module Foo
    A = 10
  end

  module Bar
    include Foo
  end
end

class Baz
  alias Bar = FooBar::Bar

  def test
    Bar::A
  end
end

Baz.new.test
