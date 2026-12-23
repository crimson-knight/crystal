def fn(a : StaticArray(T, 11)) forall T
  10
end

n = uninitialized StaticArray(Int32, 10)
fn(n)
