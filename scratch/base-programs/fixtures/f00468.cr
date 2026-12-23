class Foo(T)
  def set(value : T)
    @coco = value
  end

  def get
    @coco
  end
end

f = Foo(Int32).new
f.set 2
f.get

g = Foo(Float64).new
g.set 2.5
g.get
