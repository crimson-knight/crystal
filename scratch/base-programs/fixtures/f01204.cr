require "prelude"

class Foo
  def initialize
    @x = case 1
         when 2
           'a'
         else
           true
         end
  end

  def x
    @x
  end
end

Foo.new.x
