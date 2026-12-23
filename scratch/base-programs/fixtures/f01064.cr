module Foo
  macro included
    def self.{{@type.name.downcase.id}}
      1
    end
  end
end

class Bar
  include Foo
end

Bar.bar
