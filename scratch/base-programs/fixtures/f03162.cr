require "prelude"

module Moo
  class B
    def foo
      1
    end
  end

  C = B.new;
end

def foo
  Moo::C.foo
end

foo
