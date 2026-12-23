class Base
  def initialize
    @x = 0
  end
end

class Unreferenced < Base
  def initialize
    # missing super
  end
end

class Derived < Base
  def initialize
    super
  end

  def use_x
    @x + 100
  end
end

Derived.new.use_x
