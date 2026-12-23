class Gen(T)
end

def foo(x : Gen(typeof(1)))
end

foo(Gen(Int32).new)
