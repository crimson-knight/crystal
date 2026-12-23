module Supertype(T)
  def size
  end
end

module Abstract(T)
  include Supertype(T)

  abstract def size
end

class Concrete(T)
  include Abstract(T)
end
