p = Pointer(Number).malloc(2_u64)
p.value = 1
(p + 1_i64).value = 1.5

(p.value + (p + 1_i64).value).to_f32
