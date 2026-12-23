class Base
end

class Derived < Base
  def initialize(x : Int32)
  end
end

class Generic(T)
  def initialize
    T.new
  end

  def t
    T
  end
end

Generic(Base).new.t
