struct StaticArray(T, N)
  def size
    N
  end
end

alias Foo = Int32[3]

x = uninitialized Int32[3]
x.size
