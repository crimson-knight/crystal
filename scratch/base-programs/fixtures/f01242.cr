class Object
  def ===(other)
    self == other
  end
end

class Foo
end

class Bar
end

class Gen(T)
  def initialize
    @x = case 1
         when 2 then T.new
         else Foo.new
         end
  end

  def x
    @x
  end
end

Gen(Bar).new.x
