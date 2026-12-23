module Moo
  macro bar
    10 + 20
  end
end

enum Foo
  A = Moo.bar
end

Foo::A.value
