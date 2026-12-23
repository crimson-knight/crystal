module Moo
  abstract def each(& : Int32 -> _)
end

class Foo
  include Moo
end
