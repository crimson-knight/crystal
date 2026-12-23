dst1 = uninitialized Int32
dst2 = uninitialized Int32
asm("
  mov $$0x1234, $0
  mov $$0x5678, $1" : "=r"(dst1), "=r"(dst2))
(dst1.unsafe_shl(16)) | dst2
