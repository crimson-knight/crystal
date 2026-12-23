class Foo
  def coco
    1
  end
end

class Bar < Foo
  def coco
    2
  end
end

a = Foo.new
a = Bar.new
a.coco
