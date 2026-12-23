module Moo
  abstract class Foo
    abstract def foo
  end
end

class Bar < Moo::Foo
end
