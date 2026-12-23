module Foo
end

class Bar
  include Foo

  def foo
    1
  end
end

struct Coco
  include Foo

  def foo
    2
  end
end

p = Pointer(Foo).malloc(1_u64)
p.value = Bar.new
p.value = Coco.new
x = p.value
x.foo
