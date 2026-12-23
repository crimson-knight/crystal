module Foo
  abstract def foo
end

module Bar
  include Foo
end
