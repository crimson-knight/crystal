struct Pointer
  def self.malloc(size : Int)
    malloc(size.to_u64!)
  end
end

def foo(x : T) forall T
  p = Pointer(T).malloc(1)
  p.value = x
  p
end

p = foo({1, 2})
p.value[0] &+ p.value[1]
