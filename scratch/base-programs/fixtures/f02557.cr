class Base
end

class Var < Base
  def x=(x : Int32)
    @x = x
  end
end

class Base
  def x=(x : Int32)
    @x = x
  end
end

v = Var.new
v.x = 1
v
