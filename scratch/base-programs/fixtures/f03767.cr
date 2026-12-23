tup1 = {x: 1, y: "foo"}
tup2 = {x: 3}
tup3 = {y: "bar", x: 42}

ptr = Pointer(typeof(tup1, tup2, tup3)).malloc(1_u64)

# Here the compiler should reorder the values
# inside tup3 to match the order of tup1
ptr.value = tup3

ptr.value[:x]
