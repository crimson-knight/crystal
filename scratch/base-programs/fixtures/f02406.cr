def fn(a : StaticArray(T, N)) forall T, N
  N
end

n = uninitialized StaticArray(Int32, 10)
fn(n)
