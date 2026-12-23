module Moo
  macro bar
    1
  end
end

alias Foo = Moo

Foo.bar
