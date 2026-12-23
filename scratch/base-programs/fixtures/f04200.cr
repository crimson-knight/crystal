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

a = Bar.new
a = Foo.new
a.coco
