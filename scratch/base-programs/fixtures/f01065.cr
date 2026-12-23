module Foo
  macro extended
    def self.{{@type.name.downcase.id}}
      1
    end
  end
end

class Bar
  extend Foo
end

Bar.bar
