abstract struct Foo
end

struct Bar < Foo
end

ptr = Pointer(Foo).malloc(1_u64)
ptr.value = Bar.new
ptr.value
