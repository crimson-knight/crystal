require "prelude"

class Foo
  BAR = 1 || 2

  def foo
    BAR
  end
end

->(x : Foo) { x.foo }
