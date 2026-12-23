class Foo; end
class Bar < Foo; end

Pointer(Foo).malloc(1_u64)
