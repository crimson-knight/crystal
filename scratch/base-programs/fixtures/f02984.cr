class Foo
  def initialize(@coco : Int32)
  end
  def coco
    @coco
  end
end

f = Foo.new(2)
g = Foo.new(40)
f.coco &+ g.coco
