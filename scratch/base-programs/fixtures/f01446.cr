module Foo(T)
  def foo : T
    x = uninitialized T
    x
  end
end

module Bar(T)
  include Foo(T)
end

struct Tuple
  include Bar(Union(*T))
end

class Test
  def initialize
    @foo = 0
  end

  def test
    @foo = {@foo, 0}.foo
  end
end

Test.new.@foo
