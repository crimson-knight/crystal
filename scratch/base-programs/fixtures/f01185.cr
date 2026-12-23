require "prelude"

class Foo
  def initialize
    @x = {1 => "foo", 'a' => true}
  end

  def x
    @x
  end
end

Foo.new.x
