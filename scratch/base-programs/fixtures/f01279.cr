module Moo(T)
  def set
    @coco = 2
  end

  def coco
    @coco
  end
end

class Foo(T)
  include Moo(T)
end

f = Foo(Int32).new
f.coco
