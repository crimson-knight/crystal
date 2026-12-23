def foo(*z, a : String, b : String)
end

foo(1, 2, 3, ("foo" || nil), ("bar" || nil))
