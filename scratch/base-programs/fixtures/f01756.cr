module Bar(T)
end

module Foo
  include Bar(Int32)
end

module Bar(T)
  include Foo
end
