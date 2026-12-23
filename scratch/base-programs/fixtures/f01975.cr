class Gen(T)
end

ptr = Pointer(Gen(Char | Int32)).malloc(1_u64)
ptr.value = Gen(Int32).new
