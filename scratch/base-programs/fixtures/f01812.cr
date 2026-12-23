module Foo(T)
  @x : T?
end

module Bar(T)
  extend Foo(T)
end
