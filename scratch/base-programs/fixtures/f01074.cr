module Mod(T)
  macro included
    def self.method
      1
    end
  end
end

class Klass
  include Mod(Nil)
end

Klass.method
