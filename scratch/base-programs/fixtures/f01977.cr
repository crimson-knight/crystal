class Foo(T)
end

class Bar1
end

class Bar2
end

ptr = Pointer(Foo(Char | Int32)).malloc(1_u64)
ptr.value = Foo(Int32).new || Foo(Char | Int32).new
