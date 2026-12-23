class Base
  def initialize(@count : Int32)
  end

  def advance
    @count = @count &+ 1
  end
end

class First < Base
end

class Second < Base
end
