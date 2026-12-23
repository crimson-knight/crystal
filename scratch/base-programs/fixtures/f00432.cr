class Foo
end

class Bar < Foo
  def coco
    1
  end
end

a = Foo.new || Bar.new
b = a.as(Bar)
b.coco
