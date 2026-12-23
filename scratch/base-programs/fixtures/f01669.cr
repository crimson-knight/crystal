module Moo
  macro foo
    def self.bar
      2
    end
  end
end

class Foo
  include Moo

  foo
end

Foo.bar
