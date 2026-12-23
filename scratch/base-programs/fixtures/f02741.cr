class Foo(T)
end

alias Type = Int32 | Foo(Type)

Foo(Type).new

ptr = Pointer(Type).malloc(1_u64)
ptr.value = 1.as(Type)
ptr.value = 1
