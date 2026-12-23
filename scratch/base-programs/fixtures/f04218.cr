class Foo
  def self.coco
    1
  end
end

class Bar < Foo
  def self.coco
    2
  end
end

some_long_var = Foo || Bar
some_long_var.coco
