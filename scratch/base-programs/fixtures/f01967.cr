class Foo(*T)
end

x = 1
pointer = pointerof(x)
x = Foo(String).new
pointer
