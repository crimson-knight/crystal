class Foo
  def self.coco
    lala
  end

  def self.lala
    1
  end
end

class Bar < Foo
  def self.lala
    2
  end

  a = coco
end
a
