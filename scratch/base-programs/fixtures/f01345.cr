require "prelude"

class Foo(T)
  def initialize(@arg : T)
    @foo = [bar]
  end

  def initialize(@arg : T)
    @foo = [bar]
    yield 3
  end

  def bar
    3
  end
end

Foo.new(3).foo
