class Foo(T)
end

class Bar(T) < Foo(T)
end

class Qux
  def initialize
    @ptr = Pointer(Foo(Int32)).malloc(1_u64)
  end

  def ptr=(ptr)
    @ptr = ptr
  end
end

Bar(Int32).new
Qux.new
