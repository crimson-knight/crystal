@[Primitive(:ReferenceStorageType)]
struct ReferenceStorage(T) < Value
end

class Foo
end

ReferenceStorage(Foo?)
