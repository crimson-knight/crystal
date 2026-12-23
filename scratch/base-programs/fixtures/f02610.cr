@[Deprecated("Do not use me")]
module Foo
end

class Bar
  include Foo
end

Bar.new
