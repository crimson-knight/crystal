module Supertype
  def size
  end
end

module Abstract
  include Supertype

  abstract def size
end

class Concrete
  include Abstract
end
