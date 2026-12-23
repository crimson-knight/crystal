module Foo(T)
  @x = 0
end

module Bar(T)
  extend Foo(T)
end
