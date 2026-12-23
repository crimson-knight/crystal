struct Pointer(T)
  @[Primitive(:pointer_malloc)]
  def self.malloc(size : UInt64)
  end

  @[Primitive(:pointer_realloc)]
  def realloc(size : UInt64) : self
  end
end

x = Pointer(Int32).malloc(3) # atomic
y = Pointer(Void*).malloc(4) # non-atomic
z = y.realloc(5)
