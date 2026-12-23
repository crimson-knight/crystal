require "prelude"

class Coco < Exception
  def initialize(@x : Foo)
  end
end

class Foo
  def initialize
    @x = 1
  rescue
    raise Coco.new(self)
  end
end

Foo.new
