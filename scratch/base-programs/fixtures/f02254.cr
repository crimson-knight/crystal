def foo(x : T[N], y : T[N]) forall T, N
end

x = uninitialized UInt8[10]
y = uninitialized UInt8[11]
foo(x, y)
