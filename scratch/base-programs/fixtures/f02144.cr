@[Primitive(:ReferenceStorageType)]
struct MyRef(U) < Value
  def u
    U
  end
end

class Foo
end

MyRef(Foo).new.u
