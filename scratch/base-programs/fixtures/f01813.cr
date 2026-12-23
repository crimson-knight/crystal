module Foo
  @x = 0
end

module Bar
  include Foo
end

module Baz
  extend Bar
end
