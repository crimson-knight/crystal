@[Primitive(:ReferenceStorageType)]
struct ReferenceStorage(T) < Value
  def t
    T
  end
end

class Foo(T)
end

class Bar(T) < Foo(T)
end

ReferenceStorage(Foo(Int32)).new.t
