require "prelude"

class Foo
  def initialize
    @x = [1, 'a']
  end

  def x
    @x
  end
end

Foo.new.x
