class Foo
  def coco
    1
  end
end

class Bar < Foo
end

a = Foo.new
a = Bar.new
a.coco
