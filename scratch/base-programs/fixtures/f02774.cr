c = uninitialized Int32
a = 20
b = 22
asm(
  "add $2, $0"
     : "=r"(c)
     : "0"(a), "r"(b)
  )
c
