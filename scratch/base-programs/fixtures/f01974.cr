class Base
end

class Sub < Base
end

u = uninitialized Base

x : Pointer(Base)
x = pointerof(u)
