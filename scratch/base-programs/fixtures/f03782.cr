class Foo
  def initialize
    @coco = 2
  end

  def coco
    @coco = 1
    @coco
  end
end

f = Foo.new
f.coco
