module Moo(T)
  @x : T
end

class Foo
  include Moo(Int32)
end
