class Foo(T)
  def set(value : T)
    @coco = value
  end
end

f = Foo(Int32).new
f.set 2

g = Foo(Float64).new
g.set 2.5
g
