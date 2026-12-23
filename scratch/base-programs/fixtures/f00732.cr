def foo(*x : *T) forall T
  T
end

def foo(**x : **T) forall T
  T
end

foo(**{a: 1, b: ""})
