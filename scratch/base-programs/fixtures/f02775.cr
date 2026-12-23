dst = uninitialized Int32
asm("mov dword ptr [$0], 1234" :: "r"(pointerof(dst)) :: "intel")
dst
