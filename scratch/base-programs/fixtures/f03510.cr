require "prelude"

class A
end

class B(T) < A
end

a = B(Int32).new.as(A)
b = a.as(B)

b.is_a?(B(Int32))
