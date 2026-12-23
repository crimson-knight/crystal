module Comparable(T)
  def ==(other : T)
    (self <=> other) == 0
  end
end

struct Pointer(T)
  include Comparable(Pointer)

  def <=>(other : Pointer)
    0
  end
end

lib LibFoo
  type Ptr = Void*
end

ptr = Pointer(Void).malloc(1_u64).as(LibFoo::Ptr)
ptr == ptr
