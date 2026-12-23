class Foo
  def initialize
    @x = unless 1 == 1
           1
         else
           true
         end
  end

  def x
    @x
  end
end

Foo.new.x
