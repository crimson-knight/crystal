module Foo
end

struct NamedTuple
  include Foo
end

class Bar
  include Foo
end

def foo(x : Bar)
end

# force a name tuple instantiation
{a: 1}

x = uninitialized Foo
foo(x)
