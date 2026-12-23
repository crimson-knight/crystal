require "prelude"
class Foo
  def coco
    raise "foo"
  end
end

foo = Foo.new
f = ->foo.coco
f.call rescue 1
