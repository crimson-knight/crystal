class T(A)
end

@[Bounds(x: :non_nil)]
def take(a : T, x : T(Int32)) forall T
  {typeof(a), typeof(x)}
end

p take(1, T(Int32).new)
p take(true, T(Int32).new)
