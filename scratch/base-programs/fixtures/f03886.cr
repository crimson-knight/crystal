ptr = Pointer(Int).malloc(1_u64)
ptr.value = 1
ptr.value = 2_u8
ptr.value = 3_u16
ptr.value = 4_u32
(ptr.value + 1).to_i32
