module Foo
  @x : Int32?
end

module Bar
  include Foo
end

module Baz
  extend Bar
end
