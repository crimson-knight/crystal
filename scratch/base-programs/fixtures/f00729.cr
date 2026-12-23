class Gen(T)
end

def foo(x : T, y : Gen(T)) forall T
end

foo(1, Gen(Char).new)
