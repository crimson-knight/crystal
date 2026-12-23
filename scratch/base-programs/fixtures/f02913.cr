lib LibC
  struct Foo
    x : Int32
  end
end

p = Pointer(LibC::Foo).malloc(1_u64)
p.value.x = 1
p.value.x
