class Base(T)
end

class Derived(T) < Base(T)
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

Generic(Base(Int32)).new.t
