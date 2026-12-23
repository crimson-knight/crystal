module Foo
end

module Bar
  include Foo
end

module Foo
  include Bar
end
