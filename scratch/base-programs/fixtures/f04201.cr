class Foo
end

class Bar < Foo
end

def coco(x : Bar)
  1
end

def coco(x)
  2
end

a = Bar.new
a = Foo.new
coco(a)
