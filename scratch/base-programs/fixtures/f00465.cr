class Foo(T)
  def set
    @coco = 2
  end
end

f = Foo(Int32).new
f.set
f
