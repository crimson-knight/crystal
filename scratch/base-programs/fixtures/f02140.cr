@[Primitive(:ReferenceStorageType)]
struct ReferenceStorage(T) < Value
end

class Foo
end

class Bar
end

ReferenceStorage(Foo | Bar)
