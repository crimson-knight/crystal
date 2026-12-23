class Base
  def base
  end
end

class Base2 < Base
  def base
  end
end

b = Base.new || Base2.new
b.base

class MyBase < Base
  CONST = 1

  def base
    CONST
  end
end

MyBase.new.base
