require "prelude"

class Foo
  def obj; 1 end
end

foo = 1
foo.is_a?(Foo) && foo.obj && foo.obj
