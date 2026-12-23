module Foo
end

struct NamedTuple
  include Foo
end

x = uninitialized Foo
x = {a: 1}
