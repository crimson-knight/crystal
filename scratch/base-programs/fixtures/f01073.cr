module Doable
  macro included
    def {{@type.name.unknown}}
      "woo!"
    end
  end
end

class BobWaa
  include Doable
end
