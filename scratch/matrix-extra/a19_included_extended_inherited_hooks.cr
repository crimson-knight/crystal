annotation Table
end
module Model
  macro included
    macro inherited
      @[Table({{ @type.name.stringify }})]
      def self.table
        \{{ @def.annotation(Table)[0] }}
      end
    end
    extend Finders
  end
  module Finders
    @[Table("base")]
    def find
      "found"
    end
  end
end
class Base
  include Model
end
class User < Base
end
puts User.table
puts User.find
