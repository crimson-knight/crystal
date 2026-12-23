module Foo
  module Qux
    class Bar
    end
  end
end

class Qux
end

include Foo

Qux::Bar
