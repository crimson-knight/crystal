module Moo(T)
end

class Foo(T)
  include Moo(T)
end

ptr = Pointer(Moo(Char | Int32)).malloc(1_u64)
ptr.value = Foo(Int32).new
