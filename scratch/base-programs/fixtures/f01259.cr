module Moo(T)
  @x : T
end

class Foo(T)
  include Moo(T)
end
