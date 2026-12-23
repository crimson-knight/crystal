macro decl(n)
  %x = uninitialized StaticArray(Int32, {{n}})
  p %x.size
end
decl(3)
