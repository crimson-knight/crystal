class Foo(T)
end

class Bar
  def self.coco
    Foo(self)
  end
end

Bar.coco.new
