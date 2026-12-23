@[Primitive(:ReferenceStorageType)]
struct ReferenceStorage(T) < Value
end

{{ Value.subclasses.select(&.<=(ReferenceStorage)).size == 1 ? true : nil }}
