class Foo
  def initialize
    @x = 1
  end

  def coco
    @x
  end
end

foo = Foo.new
->foo.coco
