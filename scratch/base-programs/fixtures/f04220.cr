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

class Baz < Bar
end

some_long_var = Baz || Foo
some_long_var.coco
