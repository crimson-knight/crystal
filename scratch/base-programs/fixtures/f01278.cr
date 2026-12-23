class Foo(T)
  def set
    @coco = 2
  end

  def coco
    @coco
  end
end

f = Foo(Int32).new
f.coco
