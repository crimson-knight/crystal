class Bar
end

module Moo
  @x = uninitialized Bar
end

@[Extern]
struct Foo
  include Moo
end
