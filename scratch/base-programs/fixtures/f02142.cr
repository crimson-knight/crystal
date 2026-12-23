@[Primitive(:ReferenceStorageType)]
struct ReferenceStorage(T) < Value
  def t
    T
  end
end

class Foo
end

class Bar < Foo
end

ReferenceStorage(Foo).new.t
