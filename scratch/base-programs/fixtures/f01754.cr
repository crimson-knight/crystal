module Foo(T)
end

module Bar(T)
  include Foo(T)
end

module Foo(T)
  include Bar(T)
end
