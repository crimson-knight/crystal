dst = uninitialized Int32
asm("mov $$1234, $0" : "=r"(dst))
dst
