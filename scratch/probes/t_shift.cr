A = (1 << 16) - 1
B = 1_u64 << 40
@[Bounds(x: 1..A)]
def g(x : Int32)
end
@[Bounds(x: 1..B)]
def h(x : UInt64)
end
