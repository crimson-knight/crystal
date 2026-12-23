module Foo
  macro included
    @@x = 1

    def self.x
      @@x
    end
  end
end

class Bar
  include Foo
end

Bar.x
