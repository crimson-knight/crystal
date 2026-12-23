enum RMWBinOp
  Add = 1
end

enum Ordering
  SequentiallyConsistent = 7
end

@[Primitive(:atomicrmw)]
def atomicrmw(op : RMWBinOp, ptr : Int32*, val : Int32, ordering : Ordering, singlethread : Bool) : Int32
end

x = 1
atomicrmw(:add, pointerof(x), 2, :sequentially_consistent, false)
x
