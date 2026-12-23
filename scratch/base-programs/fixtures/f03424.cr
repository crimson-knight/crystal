module Foo
  macro extended
    @@x = 1

    def self.x
      @@x
    end
  end
end

class Bar
  extend Foo
end

Bar.x
