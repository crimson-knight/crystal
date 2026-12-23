class Object
  macro foo
    def self.bar
      2
    end
  end
end

module Moo
  foo
end

Moo.bar
