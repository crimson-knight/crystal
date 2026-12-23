module Foo
end

class Bar1
  include Foo
end

class Bar2
  include Foo
end

struct Pointer(T)
  @[Primitive(:pointer_set)]
  def value=(value : T)
  end
end

# NOTE: `typeof(v)` is `(Bar2 | Foo)*` but should most certainly be just `Foo*`
v = uninitialized Pointer(Bar1 | Bar2 | Foo)

a = uninitialized Bar1 | Bar2
v.value = a
b = uninitialized Foo
v.value = b

v
