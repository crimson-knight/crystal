@[Primitive(:ReferenceStorageType)]
struct ReferenceStorage(T) < Value
end

struct Foo
  @x = 1
end

ReferenceStorage(Foo)
