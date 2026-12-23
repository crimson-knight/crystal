lib LibC
  type X = Void*
  fun x : X
end

module Mod(T)
  def bar(other : T)
    1
  end
end

struct Pointer
  include Mod(self)

  def foo
    address
  end
end

LibC.x.foo

p = Pointer(Void).malloc(1_u64)
p.bar(p)
