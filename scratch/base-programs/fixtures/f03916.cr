class Foo
  def coco; 1; end
end

class Bar < Foo
  def coco; 2; end
end

x = -> { Foo.new || Bar.new }
x.call.coco
