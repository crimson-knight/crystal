alias Foo = Int32

module Moo
  alias Bar = Foo
  alias Foo = Moo
end
