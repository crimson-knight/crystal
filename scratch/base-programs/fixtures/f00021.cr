private module Foo
  abstract def foo
end

class Bar
  include Foo
end
