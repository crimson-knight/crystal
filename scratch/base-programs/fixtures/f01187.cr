require "prelude"

class Foo
  def initialize
    @x = /foo/
  end

  def x
    @x
  end
end

Foo.new.x
