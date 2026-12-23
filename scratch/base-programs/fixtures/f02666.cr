@[Deprecated("Do not use me")]
FOO = 1

module Foo(N)
end

class Bar
  include Foo(FOO)
end
