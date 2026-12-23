class E(T) < Exception
end
@[Bounds(x: {1..2, E(Int32)})]
def g(x : Int32)
end
