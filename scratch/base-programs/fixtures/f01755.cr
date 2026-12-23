module Foo
end

module Bar(T)
  include Foo
end

module Foo
  include Bar(Int32)
end
