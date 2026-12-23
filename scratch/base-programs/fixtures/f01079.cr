struct Number
  def abs
    self
  end
end

class Foo
  def coco
    @a = 1 || nil
    if (b = @a) && 1 == 1
      b.abs
    end
  end
end

Foo.new.coco
