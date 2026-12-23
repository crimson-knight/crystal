src = 1234
dst = uninitialized Int32
asm("mov $1, $0" : "=r"(dst) : "r"(src))
dst
