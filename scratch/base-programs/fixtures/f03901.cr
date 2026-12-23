@[Primitive(:atomicrmw)]
def atomicrmw(op : Symbol, ptr : Int32*, val : Int32, ordering : Symbol, singlethread : Bool) : Int32
end

x = 1
atomicrmw(:add, pointerof(x), 2, :sequentially_consistent, false)
x
