class Foo(T)
end

class Bar
  def self.coco
    Foo(self)
  end
end

class Baz < Bar
end

Baz.coco.new
