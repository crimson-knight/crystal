module Moo
  class B
    def foo; 1; end
  end
end

include Moo

B.new.foo
