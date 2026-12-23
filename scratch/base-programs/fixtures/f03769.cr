tup1 = {x: 21, y: "foo"}
tup2 = {x: 3}

union1 = tup1 || tup2

tup3 = {y: "bar", x: 42}
tup4 = {x: 4}

union2 = tup3 || tup4

ptr = Pointer(typeof(union1, union2)).malloc(1_u64)

# Here the compiler should reorder the values inside
# tup3 inside union2 to match the order of tup1
ptr.value = union2

ptr.value[:x]
