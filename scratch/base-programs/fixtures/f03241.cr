def coco(x : Int32)
  2
end

def coco(x)
  3
end

class Foo
  def foo
    coco(1 || nil)
  end
end

class Bar < Foo
end

(Foo.new || Bar.new).foo
